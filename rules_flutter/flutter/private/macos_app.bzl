"""Tier 1 macOS application assembly (private implementation).

Holds `flutter_macos_app` with the engine import and the internal build
steps. `flutter/macos.bzl` loads the public names back and re-exports them,
so user BUILD files are unaffected.

Usage: see flutter/macos.bzl for public API.
"""

load("@bazel_skylib//rules:expand_template.bzl", "expand_template")
load("@rules_apple//apple:apple.bzl", "apple_dynamic_framework_import")
load("@rules_apple//apple:macos.bzl", "macos_application")
load("@rules_swift//swift:swift.bzl", "swift_library")
load("//flutter/private:apple_backend.bzl", "apple_backend_error", "apple_backend_message")
load("//flutter/private:apple_bundle_version.bzl", "apple_app_version", "apple_info_plist_version")
load("//flutter/private:apple_executable_name.bzl", "apple_executable_name")
load("//flutter/private:apple_runner_sources.bzl", "discover_apple_runner_sources", "emit_apple_runner_objc")
load("//flutter/private:apple_symbols.bzl", "declare_apple_app_symbols")
load("//flutter/private:asset_catalog.bzl", "accent_color_plist", "discover_asset_catalog")
load("//flutter/private:constants.bzl", _MACOS_MINIMUM_OS_VERSION = "MACOS_MINIMUM_OS_VERSION")
load("//flutter/private:flutter_apple_plugins_aggregator.bzl", _flutter_apple_plugins_aggregator = "flutter_apple_plugins_aggregator")
load(
    "//flutter/private:flutter_macos_application.bzl",
    "MACOS_KERNEL_BLOB_BUNDLE_DIR",
    _flutter_macos_framework_rule = "flutter_macos_framework",
    _flutter_macos_kernel_blob_rule = "flutter_macos_kernel_blob",
    _flutter_macos_native_libs_rule = "flutter_macos_native_libs",
    _flutter_macos_privacy_manifests_rule = "flutter_macos_privacy_manifests",
)
load("//flutter/private:flutter_macos_registrant.bzl", _flutter_macos_registrant_rule = "flutter_macos_registrant")
load("//flutter/private:flutter_plist_merge.bzl", _flutter_entitlements_merge = "flutter_entitlements_merge", _flutter_plist_merge = "flutter_plist_merge")
load("//flutter/private:flutter_plist_values.bzl", _flutter_apple_plist_values_internal = "flutter_apple_plist_values_internal")
load("//flutter/private:runner_module.bzl", "runner_module_name")
load("//flutter/private:runner_resources.bzl", "discover_runner_resources")
load("//flutter/private:validation.bzl", "validate_minimum_os_version")

visibility(["//flutter/..."])

MACOS_MINIMUM_OS_VERSION = _MACOS_MINIMUM_OS_VERSION

def _engine_framework_select():
    """Selects FlutterMacOS.framework for the build mode: debug, profile or release."""
    return select({
        Label("@rules_flutter//flutter/private:dbg"): [Label("@flutter_macos_engine//:engine_debug_library")],
        Label("@rules_flutter//flutter/private:profile"): [Label("@flutter_macos_engine//:engine_profile_library")],
        "//conditions:default": [Label("@flutter_macos_engine//:engine_library")],
    })

# rule_test_coverage: no-actions
def flutter_macos_engine(name, backend = "rules_apple", **kwargs):
    """Imports the FlutterMacOS.framework engine for the build mode.

    Debug mode (-c dbg): JIT engine for iterative development.
    Profile mode (-c opt with `//flutter:profile`): AOT engine with the VM
    service, for DevTools.
    Release mode (-c opt / default): AOT engine for production.

    Args:
        name: Target name. Add to swift_library deps for runner.
        backend: Apple bundling backend: `"rules_apple"`, the default and the
            only one. `"xtool"` was removed in 1.0.0 and fails at analysis.
        **kwargs: Additional arguments (e.g. visibility, tags).
    """
    tags = kwargs.pop("tags", ["manual"])
    error = apple_backend_message("flutter_macos_engine", name, backend)
    if error:
        apple_backend_error(name = name, message = error, tags = tags, visibility = kwargs.get("visibility"))
        return
    apple_dynamic_framework_import(
        name = name,
        framework_imports = _engine_framework_select(),
        tags = tags,
        **kwargs
    )

def _macos_resolve_entitlements(
        name,
        entitlements,
        additional_entitlements,
        info_plist_values,
        info_plist_value_files,
        development_language,
        internal_tags):
    """Discovers the conventional entitlements pair, substitutes variables, and merges additions.

    flutter create always emits both files; their absence is an error rather
    than a "ship without entitlements" fallback. Without entitlements the
    bundle is adhoc-signed unsandboxed and `getApplicationDocumentsDirectory()`
    resolves to ~/Documents instead of the app container, diverging from
    `flutter build macos`.
    """
    resolved = entitlements
    if resolved == None:
        debug_present = native.glob(
            ["macos/Runner/DebugProfile.entitlements"],
            allow_empty = True,
        )
        release_present = native.glob(
            ["macos/Runner/Release.entitlements"],
            allow_empty = True,
        )
        if debug_present and release_present:
            resolved = select({
                Label("@rules_flutter//flutter/private:dbg"): "macos/Runner/DebugProfile.entitlements",
                # The Xcode project `flutter create` writes signs Profile with
                # these too: the VM service needs `network.server`.
                Label("@rules_flutter//flutter/private:profile"): "macos/Runner/DebugProfile.entitlements",
                "//conditions:default": "macos/Runner/Release.entitlements",
            })
        elif debug_present or release_present:
            fail(
                "flutter_macos_app(name = %r): found one of " % name +
                "macos/Runner/DebugProfile.entitlements / " +
                "Release.entitlements but not both. " +
                "Provide both (run `flutter create --platforms=macos .`) " +
                "or pass `entitlements = ` explicitly.",
            )
        else:
            fail(
                "flutter_macos_app(name = %r): no entitlements file " % name +
                "found. Expected " +
                "macos/Runner/DebugProfile.entitlements and " +
                "Release.entitlements (generated by " +
                "`flutter create --platforms=macos .`), " +
                "or pass `entitlements = ` explicitly.",
            )

    if resolved:
        _flutter_apple_plist_values_internal(
            name = "__%s_entitlements_base" % name,
            src = resolved,
            values = info_plist_values,
            value_files = info_plist_value_files,
            development_language = development_language,
            tags = internal_tags,
            visibility = ["//visibility:private"],
        )
        resolved = "__%s_entitlements_base" % name

    # Fold the app's own entitlement additions into whichever base the
    # compilation mode selected. One declaration, both configurations —
    # the point being that a capability the app needs is not something the
    # release build should silently lose.
    if additional_entitlements:
        if type(additional_entitlements) == "list":
            resolved_additions = []
            for idx, addition in enumerate(additional_entitlements):
                add_target = "__%s_entitlements_addition_%d" % (name, idx)
                _flutter_apple_plist_values_internal(
                    name = add_target,
                    src = addition,
                    values = info_plist_values,
                    value_files = info_plist_value_files,
                    development_language = development_language,
                    tags = internal_tags,
                    visibility = ["//visibility:private"],
                )
                resolved_additions.append(":" + add_target)
        else:
            resolved_additions = additional_entitlements
        _flutter_entitlements_merge(
            name = "__%s_entitlements" % name,
            base = resolved,
            additions = resolved_additions,
            tags = internal_tags,
            visibility = ["//visibility:private"],
        )
        resolved = "__%s_entitlements" % name
    return resolved

def _macos_build_frameworks(name, application, patching, engine, internal_tags, exclude_plugins = []):
    """Emits the registrant, App.framework, native libs and engine targets.

    Args:
      name: The app name; internal targets derive from it.
      application: The flutter_application target.
      patching: Struct of `minimum_os_version` and `allow_non_macho`.
      engine: The caller's engine target, or None to generate one.
      internal_tags: Tags for the generated targets.
      exclude_plugins: Implementing package names omitted from the registrant.

    Returns:
      The engine target label to link the runner against.
    """

    # 1. Generate macOS Swift plugin registrant.
    _flutter_macos_registrant_rule(
        name = "__%s_registrant" % name,
        application = application,
        exclude_plugins = exclude_plugins,
        tags = internal_tags,
        visibility = ["//visibility:private"],
    )

    # 2. Assemble App.framework (versioned layout with AOT dylib + flutter_assets).
    #    A debug build leaves the kernel out of the framework zip and bundles
    #    it on its own (2b), so a Dart edit does not rebuild the zip.
    _flutter_macos_framework_rule(
        name = "__%s_app_framework" % name,
        application = application,
        minimum_os_version = patching.minimum_os_version if patching.explicit_minimum_os_version else "",
        allow_non_macho = patching.allow_non_macho,
        split_debug_kernel = True,
        tags = internal_tags,
        visibility = ["//visibility:private"],
    )

    # 2b. The debug kernel the framework above leaves out; empty in a release
    #     or profile build.
    _flutter_macos_kernel_blob_rule(
        name = "__%s_kernel_blob" % name,
        application = application,
        tags = internal_tags,
        visibility = ["//visibility:private"],
    )

    # 3. Expose native plugin .dylib files for bundling.
    _flutter_macos_native_libs_rule(
        name = "__%s_native_libs" % name,
        application = application,
        minimum_os_version = patching.minimum_os_version,
        allow_non_macho = patching.allow_non_macho,
        tags = internal_tags,
        visibility = ["//visibility:private"],
    )

    # 3b. Expose plugin PrivacyInfo.xcprivacy files for bundling.
    _flutter_macos_privacy_manifests_rule(
        name = "__%s_privacy_manifests" % name,
        application = application,
        tags = internal_tags,
        visibility = ["//visibility:private"],
    )

    # 4. Import FlutterMacOS.framework engine — auto-select debug/release.
    if engine:
        return engine
    flutter_macos_engine(
        name = "__%s_engine" % name,
        tags = internal_tags,
        visibility = ["//visibility:private"],
    )
    return "__%s_engine" % name

def _macos_build_runner(name, menu_xib, display_name, module_name, runner, engine_target, internal_tags):
    """Builds the rules_apple runner library with the preprocessed menu XIB.

    Args:
        name: The app name; internal targets derive from it.
        menu_xib: Optional MainMenu.xib override label.
        display_name: User-facing display name for the menu template.
        module_name: Swift module name of the runner.
        runner: Struct with `discovered` (from `discover_apple_runner_sources`) and `deps`.
        engine_target: Engine framework target label.
        internal_tags: Tags for internal targets.
    """
    menu_xib_template = menu_xib if menu_xib != None else "macos/Runner/Base.lproj/MainMenu.xib"
    expand_template(
        name = "__%s_menu_xib" % name,
        template = menu_xib_template,
        out = "__%s/Base.lproj/MainMenu.xib" % name,
        substitutions = {
            "APP_NAME": display_name,
            "customModule=\"Runner\"": "customModule=\"%s\"" % module_name,
        },
        tags = internal_tags,
        visibility = ["//visibility:private"],
    )
    objc_deps = emit_apple_runner_objc(
        name = name,
        runner_dir = "macos/Runner",
        discovered = runner.discovered,
        deps = [
            engine_target,
            "__%s_apple_plugins" % name,
        ] + runner.deps,
        internal_tags = internal_tags,
    )
    swift_library(
        name = "__%s_runner" % name,
        srcs = runner.discovered.swift_srcs + ["__%s_registrant" % name],
        data = ["__%s_menu_xib" % name],
        module_name = module_name,
        copts = runner.discovered.bridging_copts if runner.discovered.bridging_copts else None,
        tags = internal_tags,
        visibility = ["//visibility:private"],
        deps = [
            engine_target,
            "__%s_apple_plugins" % name,
        ] + objc_deps + runner.deps,
    )

def _macos_discover_app_icons(app_icons, resources):
    """Discovers the catalog, split for rules_apple; silently absent on iOS-only trees.

    Discovery is per-platform and its absence is silent: a tree that only
    ever ran `flutter create --platforms=ios .` has no catalog here, and an
    app with neither a catalog nor an `app_icons` has said nothing either
    way, so it ships no icon and there is nothing to report. The other sets
    of the catalog are compiled with the icon either way; see
    `asset_catalog.bzl`.
    """
    return discover_asset_catalog("macos/Runner", app_icons, resources, alternate_icons = False)

def _macos_resolve_info_plist(
        name,
        info_plist,
        app_icons,
        minimum_os_version,
        info_plist_values,
        info_plist_value_files,
        development_language,
        internal_tags):
    """Preprocesses the Info.plist and drops the scaffold's empty icon key.

    `flutter create` writes `CFBundleIconFile` as `<string></string>` for
    Xcode to fill in. Nothing fills it in here, and `macos_application`
    generates its own `CFBundleIconFile` from the icon catalog — so with an
    app icon the two disagree and plisttool refuses the build outright.
    Only when there is an icon, and only when the value is empty: a plist
    that names a real icon file still conflicts, and still says so.
    """
    template = info_plist if info_plist else "macos/Runner/Info.plist"
    _flutter_apple_plist_values_internal(
        name = "__%s_info_plist" % name,
        src = template,
        values = info_plist_values,
        value_files = info_plist_value_files,
        development_language = development_language,
        default_values = {
            "PRODUCT_COPYRIGHT": "",
            "MACOSX_DEPLOYMENT_TARGET": minimum_os_version,
        },
        preserve_vars = ["FLUTTER_BUILD_NAME", "FLUTTER_BUILD_NUMBER"],
        tags = internal_tags,
        visibility = ["//visibility:private"],
    )
    actual_info_plist = "__%s_info_plist" % name
    if app_icons:
        _flutter_plist_merge(
            name = "__%s_info_plist_icon" % name,
            base = actual_info_plist,
            additions = [],
            drop_empty_keys = ["CFBundleIconFile"],
            mode = "supplement",
            output_basename = "Info.plist",
            tags = internal_tags,
            visibility = ["//visibility:private"],
        )
        actual_info_plist = "__%s_info_plist_icon" % name
    return actual_info_plist

def _macos_resolve_version(name, application, version, internal_tags, minimum_os_version = "", visibility = None):
    """Returns the app's version, making the default one from the application."""
    return apple_app_version(
        name,
        application,
        version,
        internal_tags,
        platform_type = "macos",
        minimum_os_version = minimum_os_version,
        visibility = visibility,
    )

def _macos_emit_rules_apple_bundle(name, bundle):
    """Emits the final rules_apple macos_application bundle target."""
    macos_application(
        name = name,
        bundle_id = bundle.bundle_id,
        bundle_name = bundle.display_name,
        minimum_os_version = bundle.minimum_os_version,
        infoplists = [bundle.actual_info_plist] + bundle.accent_plists,
        version = bundle.version,
        app_icons = bundle.app_icons,
        resources = bundle.resources,
        additional_contents = bundle.flutter_contents,
        entitlements = bundle.entitlements,
        deps = ["__%s_runner" % name],
        tags = bundle.tags,
        visibility = bundle.visibility,
        **bundle.kwargs
    )

def flutter_macos_app(
        name,
        application,
        bundle_id,
        app_name = None,
        minimum_os_version = None,
        info_plist = None,
        info_plist_values = {},
        info_plist_value_files = {},
        development_language = "en",
        version = None,
        additional_contents = {},
        entitlements = None,
        additional_entitlements = [],
        app_icons = None,
        accent_color = None,
        runner_resources = None,
        resources = [],
        runner_deps = [],
        exclude_plugins = [],
        runner_provided_plugins = [],
        srcs = None,
        engine = None,
        menu_xib = None,
        allow_non_macho = [],
        backend = "rules_apple",
        **kwargs):
    """Builds a Flutter macOS .app bundle from a flutter_application target.

    Discovers runner files from the conventional `macos/Runner/` directory
    (as generated by `flutter create --platforms=macos .`) and wires up all
    internal targets automatically.

    Prerequisites — the package must contain:
        - `macos/Runner/**/*.swift` (AppDelegate, MainFlutterWindow, etc.; `.m`,
          `.mm`, `.c`, `.h`, and `Runner-Bridging-Header.h` under `macos/Runner/`
          are also compiled automatically)
        - `macos/Runner/Base.lproj/MainMenu.xib`
        - `macos/Runner/Info.plist`
        - `macos/Runner/DebugProfile.entitlements`, `Release.entitlements`
    Generate these with: `flutter create --platforms=macos .`

    Entitlements differ between debug and release, and that is a property of
    the `flutter create` scaffold rather than of these rules. `flutter
    create` writes `com.apple.security.network.server` and
    `com.apple.security.cs.allow-jit` into **DebugProfile.entitlements
    only**; `Release.entitlements` declares nothing but
    `com.apple.security.app-sandbox`. The macro selects between the two by
    compilation mode, so a sandboxed `-c opt` bundle has neither
    `network.server` nor `network.client` — the sandbox denies the socket
    with no build error and no runtime exception, and a networked app simply
    finds no peers. (`network.client` is absent from *both* files: most
    Flutter apps network through `NSURLSession`, which the sandbox exempts.
    A raw socket is not exempt.)

    Use `additional_entitlements` for any capability the app itself needs:
    additions are merged into whichever base the compilation mode selected,
    so one declaration covers both. Reach for `entitlements` only to replace
    the selection wholesale.

    Args:
        name: Target name (Bazel identifier). The runner's Swift module name
            is derived from it, so it must be a bare Swift identifier.
        application: A flutter_application target (required).
        bundle_id: CFBundleIdentifier (required — rules_apple constraint).
        app_name: User-facing display name (menu bar, window title). Defaults to name.
            The program inside the app has this name too, or `Runner` when
            `codesign` would not find it: with an accent, in Korean, and so on.
            `executable_name` sets another one. A `select()` is not checked.
        minimum_os_version: Minimum macOS version. Defaults to `MACOS_MINIMUM_OS_VERSION`.
        info_plist: Override conventional macos/Runner/Info.plist.
        info_plist_values: Mapping from `$(VAR)` / `${VAR}` placeholder names
            to replacement strings applied to `Info.plist` and entitlements
            files. Values are XML-escaped and cannot contain nested `$(...)` or
            `${...}` references. Accepts `select()`.
        info_plist_value_files: Mapping from placeholder variable names to
            single-file labels whose contents provide the replacement strings
            (read inside the build action so contents never appear on the
            command line). Values are embedded in the built app and remote
            cache, so they are not secrets.
        development_language: Replacement for `$(DEVELOPMENT_LANGUAGE)` in
            `Info.plist`. Defaults to `"en"`.
        version: The bundle's version target (`AppleBundleVersionInfo`, such
            as an `apple_bundle_version`). Defaults to `<name>_version`, a
            `flutter_apple_bundle_version` of `application`: the pubspec's
            `version: 1.2.3+4` gives `CFBundleShortVersionString` 1.2.3 and
            `CFBundleVersion` 4, as `flutter build` does, and the
            `--@rules_flutter//flutter:build_name` and `build_number` flags
            and the application's `build_name` and `build_number` win. Pass
            the same target to the app's extensions. `$(FLUTTER_BUILD_NAME)`
            and `$(FLUTTER_BUILD_NUMBER)` in the Info.plist get its values.
        additional_contents: Extra content for the bundle (merged with Flutter defaults).
        entitlements: Override entitlements wiring. By default the macro
            auto-discovers `macos/Runner/{DebugProfile,Release}.entitlements`
            (both files are required when this attribute is unset; their
            absence indicates a misconfigured runner). Pass a label to
            override, or a `select()` literal to control per-config
            selection yourself.
        additional_entitlements: Entitlement plist files merged into the
            base entitlements in **every** compilation mode — the additive
            seam for an app that needs one more `com.apple.security.*` key
            without taking over the `flutter create` files. A key the base
            already declares with the same value is deduped; a different
            value is a hard error naming the key and both files. Compose
            `flutter_entitlements_merge` directly for anything more. When
            given as a list, placeholders in each file are substituted using
            `info_plist_values` / `info_plist_value_files`; a `select()` value
            is forwarded unmodified to the merge step (wrap selected targets
            with `flutter_apple_plist_values` if they contain placeholders).
        app_icons: The app icon, as the files of an `.appiconset` or of an
            Icon Composer `.icon` bundle. Defaults to what Xcode takes from
            the tree `flutter create` writes: `macos/Runner/AppIcon.icon`
            when that folder exists (Xcode 26 or newer), else
            `macos/Runner/Assets.xcassets/AppIcon.appiconset`. Other icon
            sets of the catalog are left out (`macos_application` has no
            alternate icons); a catalog with icon sets but no `AppIcon` gives
            no icon. Each set left out gets a load-time warning. Pass a list to name a
            different one; pass `[]` to ship no icon. rules_apple refuses an
            `.appiconset` and a `.icon` bundle together, so name exactly one
            kind. Every other set of `macos/Runner/Assets.xcassets` (images,
            colours, data) is compiled into `Assets.car` whatever this says;
            a file of it whose path is also a string in `resources` is taken
            once. Discovery is per-platform and its absence is silent: a
            tree that only ever ran `flutter create --platforms=ios .` has
            no catalog here.
        accent_color: The name of a colour set in the app's asset catalog
            to use as the app's accent colour (Xcode's
            `ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME`, which
            `flutter create`'s project does not set). Adds
            `NSAccentColorName` to the Info.plist, as actool's
            `--accent-color` does.
        runner_resources: The Runner files Xcode copies into the app besides
            code, plists and the asset catalog. `None` (the default) takes
            what `macos/Runner` has of `*.lproj/*.strings`,
            `*.lproj/*.stringsdict`, `*.xcstrings`, `PrivacyInfo.xcprivacy`
            and `GoogleService-Info.plist`, and warns at load time about
            other files in a `*.lproj` folder or another sub folder (not
            the asset catalog, `AppIcon.icon` or `.xcconfig` files). A list takes exactly those
            files (`[]`: none), such as one `GoogleService-Info.plist` per
            flavor. `.lproj` folders stay folders; the other files go to
            the app's `Contents/Resources`. A discovered file is left out when a string in
            `resources` names a file for the same place in the bundle (the
            same name, in the same `.lproj` folder), with a warning, so an older BUILD file
            that lists `ios/config/prod/GoogleService-Info.plist` keeps
            working. The macro cannot see the files behind a label or a
            `select()` in `resources`: the same file twice is bundled once,
            two different files for one place fail the build in rules_apple
            ("Multiple files would be placed at ..."); set
            `runner_resources = []` then.
        resources: Extra resources. MainMenu.xib is wired separately, through
            the runner library, so that ibtool resolves its Swift classes
            against the runner's module. Resources passed here are compiled
            against the app target's name instead, which is not a module any
            target produces — so a XIB listed here cannot reference the
            runner's Swift classes (an `@objc` class name works regardless).
        runner_deps: Extra `swift_library` labels to link into the runner, so
            the runner's sources can `import` them and the binary carries
            their code. Added to the generated `__<name>_runner` library's
            `deps`; `deps` itself is the macro's and cannot be passed through
            **kwargs. For App Intents, pass the library here *and* to
            rules_apple's `app_intents` (which passes through **kwargs):
            `app_intents` only extracts the metadata, it does not link.
        exclude_plugins: Implementing package names to leave out of the app:
            their native libraries are not compiled, not linked, and not
            registered. A name that is not a native macOS plugin of the
            application is an error, listing the valid names.
        runner_provided_plugins: Pub package names of plugins whose native
            code the runner provides itself, in `runner_deps`. Their Apple
            plugin libraries from the pub hub are neither built nor linked;
            the registrant still registers them. A name that is no macOS
            plugin library of the application is an error, listing the
            valid names.
        srcs: Override conventional `macos/Runner/**/*.swift` runner sources (also
            disables automatic Objective-C/bridging discovery under `macos/Runner/`).
        engine: Override default macOS engine target.
        menu_xib: Override conventional `macos/Runner/Base.lproj/MainMenu.xib`.
        allow_non_macho: Explicit allow-list of binary or framework names
            allowed to pass through unpatched when they are not 64-bit or
            universal Mach-O binaries. A 64-bit or universal Mach-O binary
            is always patched (and stripped when requested); patch failures
            are errors even for allowed names.
        backend: Apple bundling backend: `"rules_apple"`, the default and the
            only one. `"xtool"` was removed in 1.0.0 and fails at analysis, as
            do the signing attributes only it read (`zsign`, `certificate`,
            `certificate_password`, `certificate_password_env`,
            `certificate_password_file`).
        **kwargs: Passed through to `macos_application`. The macro sets
            `app_icons` itself, so pass the named parameter instead.
    """

    # The file attributes as given, before the macro resolves them: Runner
    # files they name need no "not bundled" warning.
    used_files = [
        info_plist,
        info_plist_value_files,
        version,
        additional_contents,
        entitlements,
        additional_entitlements,
        app_icons,
        resources,
        runner_deps,
        srcs,
        engine,
        menu_xib,
        dict(kwargs),
    ]

    explicit_minimum_os_version = minimum_os_version != None
    if minimum_os_version == None:
        minimum_os_version = MACOS_MINIMUM_OS_VERSION
    display_name = app_name or name
    tags = kwargs.pop("tags", ["manual"])
    internal_tags = tags if "manual" in tags else tags + ["manual"]
    visibility = kwargs.pop("visibility", None)
    error = (
        apple_backend_message("flutter_macos_app", name, backend, kwargs) or
        apple_executable_name("flutter_macos_app", name, display_name, kwargs)
    )
    if error:
        apple_backend_error(
            name = name,
            message = error,
            tags = tags,
            visibility = visibility,
            testonly = kwargs.get("testonly", False),
        )
        return
    validate_minimum_os_version("flutter_macos_app", name, minimum_os_version, _MACOS_MINIMUM_OS_VERSION, "macOS")

    module_name = runner_module_name("flutter_macos_app", name)

    # Auto-discover the conventional entitlements pair. flutter create
    # always emits both files; treat their absence as an error rather
    # than a "ship without entitlements" fallback. Without entitlements
    # the bundle is adhoc-signed unsandboxed and
    # `getApplicationDocumentsDirectory()` resolves to ~/Documents
    # instead of ~/Library/Containers/<bundle-id>/Data/Documents,
    # diverging from `flutter build macos`.
    entitlements = _macos_resolve_entitlements(
        name,
        entitlements,
        additional_entitlements,
        info_plist_values,
        info_plist_value_files,
        development_language,
        internal_tags,
    )

    # -- Internal targets (all __{name}_ prefixed) --

    patching = struct(
        minimum_os_version = minimum_os_version,
        explicit_minimum_os_version = explicit_minimum_os_version,
        allow_non_macho = allow_non_macho,
    )
    engine_target = _macos_build_frameworks(name, application, patching, engine, internal_tags, exclude_plugins = exclude_plugins)

    # 5. Discover runner Swift/Objective-C sources and build swift_library.
    discovered_runner = discover_apple_runner_sources("macos/Runner", srcs)

    # 5b. Aggregate Apple plugin libraries from the application's transitive
    # FlutterInfo so the runner's swift_library imports + links each pub
    # plugin's Swift module.
    _flutter_apple_plugins_aggregator(
        name = "__%s_apple_plugins" % name,
        application = application,
        platform = "macos",
        exclude_plugins = exclude_plugins,
        runner_provided_plugins = runner_provided_plugins,
        tags = internal_tags,
        visibility = ["//visibility:private"],
    )

    runner = struct(discovered = discovered_runner, deps = runner_deps)
    _macos_build_runner(name, menu_xib, display_name, module_name, runner, engine_target, internal_tags)

    # 6b. App icon — the conventional catalog `flutter create` writes, unless
    #     the caller named something else. Discovered for the same reason the
    #     entitlements and the launch storyboard are: the scaffold is the app's
    #     answer until it says otherwise, and leaving this one undiscovered
    #     meant every Bazel-built Flutter app shipped the generic icon while
    #     sixteen PNGs sat in the tree that nothing read.
    #
    #     `None` means discover, `[]` means ship none: both states are sayable,
    #     and an app with no catalog at all is the second without having to
    #     write it.
    catalog = _macos_discover_app_icons(app_icons, resources)
    app_icons = catalog.app_icons
    accent_plists = accent_color_plist(name, accent_color, catalog.resources, resources, internal_tags)
    runner_files = discover_runner_resources(
        "macos/Runner",
        handled = ["macos/Runner/Base.lproj/MainMenu.xib"],
        runner_resources = runner_resources,
        resources = resources,
        used = used_files + [discovered_runner.all_files],
    )

    # 7. Info.plist — preprocess to resolve Xcode variables that rules_apple
    #    doesn't handle (PRODUCT_COPYRIGHT, DEVELOPMENT_LANGUAGE).
    actual_info_plist = _macos_resolve_info_plist(
        name,
        info_plist,
        app_icons,
        minimum_os_version,
        info_plist_values,
        info_plist_value_files,
        development_language,
        internal_tags,
    )

    # 8. Version — make the default version from the application if not provided.
    version = _macos_resolve_version(name, application, version, internal_tags, minimum_os_version = minimum_os_version, visibility = visibility)
    actual_info_plist = apple_info_plist_version(name, actual_info_plist, version, internal_tags)

    # 9. Assemble Flutter additional_contents. The debug kernel travels
    #    outside App.framework.zip (step 2b).
    flutter_contents = {
        "__%s_app_framework" % name: "Frameworks",
        "__%s_native_libs" % name: "Frameworks",
        "__%s_privacy_manifests" % name: "Resources",
        "__%s_kernel_blob" % name: MACOS_KERNEL_BLOB_BUNDLE_DIR,
    }
    flutter_contents.update(additional_contents)

    # 10. Final bundle target.
    bundle = struct(
        display_name = display_name,
        bundle_id = bundle_id,
        minimum_os_version = minimum_os_version,
        actual_info_plist = actual_info_plist,
        version = version,
        app_icons = app_icons,
        accent_plists = accent_plists,
        resources = catalog.caller_resources + catalog.resources + runner_files,
        flutter_contents = flutter_contents,
        entitlements = entitlements,
        tags = tags,
        visibility = visibility,
        kwargs = kwargs,
    )
    _macos_emit_rules_apple_bundle(name, bundle)
    declare_apple_app_symbols(
        name,
        tags,
        visibility,
        testonly = kwargs.get("testonly", False),
    )
