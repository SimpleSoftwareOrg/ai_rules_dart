"""Tier 1 iOS application assembly (private implementation).

Holds `flutter_ios_app` with the engine import, the internal build steps and
the storyboard constants the bundle resolves. `flutter/ios.bzl` loads the
public names back and re-exports them, so user BUILD files are unaffected.

Usage: see flutter/ios.bzl for public API.
"""

load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_apple//apple:apple.bzl", "apple_dynamic_framework_import", "apple_dynamic_xcframework_import")
load("@rules_apple//apple:ios.bzl", "ios_application")
load("@rules_apple//apple:resources.bzl", "apple_resource_group")
load("@rules_swift//swift:swift.bzl", "swift_library")
load("//flutter/private:apple_backend.bzl", "apple_backend_error", "apple_backend_message")
load("//flutter/private:apple_bundle_version.bzl", "apple_app_version", "apple_info_plist_version")
load("//flutter/private:apple_runner_sources.bzl", "discover_apple_runner_sources", "emit_apple_runner_objc")
load("//flutter/private:apple_symbols.bzl", "declare_apple_app_symbols")
load("//flutter/private:asset_catalog.bzl", "accent_color_plist", "discover_asset_catalog")
load("//flutter/private:constants.bzl", _IOS_MINIMUM_OS_VERSION = "IOS_MINIMUM_OS_VERSION")
load("//flutter/private:flutter_apple_plugins_aggregator.bzl", _flutter_apple_plugins_aggregator = "flutter_apple_plugins_aggregator")
load(
    "//flutter/private:flutter_ios_application.bzl",
    _HOOK_FRAMEWORKS_DIR = "HOOK_FRAMEWORKS_DIR",
    _flutter_ios_application = "flutter_ios_application",
    _flutter_ios_dsym_dep_rule = "flutter_ios_dsym_dep",
    _flutter_ios_framework_rule = "flutter_ios_framework",
    _flutter_ios_model_application_rule = "flutter_ios_model_application",
    _flutter_ios_native_frameworks_rule = "flutter_ios_native_frameworks",
    _flutter_ios_privacy_manifests_rule = "flutter_ios_privacy_manifests",
)
load("//flutter/private:flutter_ios_registrant.bzl", _flutter_ios_registrant_rule = "flutter_ios_registrant")
load("//flutter/private:flutter_plist_merge.bzl", _flutter_entitlements_merge = "flutter_entitlements_merge", _flutter_plist_merge = "flutter_plist_merge")
load("//flutter/private:flutter_plist_values.bzl", _flutter_apple_plist_values_internal = "flutter_apple_plist_values_internal")
load("//flutter/private:ios_entitlements.bzl", "resolve_ios_entitlements")
load("//flutter/private:ipad_app_icon.bzl", "flutter_ipad_app_icons")
load("//flutter/private:runner_module.bzl", "runner_module_name")
load("//flutter/private:runner_resources.bzl", "discover_runner_resources")
load("//flutter/private:validation.bzl", "validate_minimum_os_version")

visibility(["//flutter/..."])

IOS_MINIMUM_OS_VERSION = _IOS_MINIMUM_OS_VERSION

IOS_DEFAULT_LAUNCH_STORYBOARD = "@rules_flutter//flutter/private/runners/ios:Base.lproj/LaunchScreen.storyboard"
IOS_DEFAULT_MAIN_STORYBOARD = "@rules_flutter//flutter/private/runners/ios:Base.lproj/Main.storyboard"

# The Dart VM service's Info.plist keys, merged into non-release builds so
# the engine can advertise the service over mDNS. Matches flutter_tools'
# xcode_backend.dart, which only adds them for non-release configurations.
_DART_VM_SERVICE_PLIST = "@rules_flutter//flutter/private/runners/ios:DartVmServiceMdns.plist"

# Xcode writes `UIRequiredDeviceCapabilities = [arm64]` into the Info.plist of
# an arm64 device build, and nothing for the simulator; rules_apple writes
# nothing. A device build gets it unless the app's Info.plist declares the key.
_DEVICE = Label("@apple_support//constraints:device")
_DEVICE_CAPABILITIES = [
    '<?xml version="1.0" encoding="UTF-8"?>',
    '<plist version="1.0">',
    "<dict>",
    "<key>UIRequiredDeviceCapabilities</key>",
    "<array><string>arm64</string></array>",
    "</dict>",
    "</plist>",
]

def _engine_xcframework_select():
    """Selects the Flutter.xcframework engine for the active compilation mode.

    Debug (-c dbg): JIT engine (simulator). Profile (-c opt with
    `//flutter:profile`): the profile AOT engine (device). Release (-c opt /
    default): AOT engine (device). The labels resolve through rules_flutter's
    own repo mapping, so a consumer needs none of these repos in `use_repo`.
    """
    return select({
        Label("@rules_flutter//flutter/private:dbg"): [Label("@flutter_ios_engine//:Flutter_xcframework_debug")],
        Label("@rules_flutter//flutter/private:profile"): [Label("@flutter_ios_engine_profile//:Flutter_xcframework")],
        "//conditions:default": [Label("@flutter_ios_engine//:Flutter_xcframework")],
    })

# rule_test_coverage: no-actions
def flutter_ios_engine(name, backend = "rules_apple", **kwargs):
    """Imports the Flutter.xcframework engine, auto-selecting debug or release.

    Debug mode (-c dbg): JIT engine for simulator.
    Release mode (-c opt / default): AOT engine for device.

    Args:
        name: Target name. Add to swift_library deps for runner.
        backend: Apple bundling backend: `"rules_apple"`, the default and the
            only one. `"xtool"` was removed in 1.0.0 and fails at analysis.
        **kwargs: Additional arguments (e.g. visibility, tags).
    """
    tags = kwargs.pop("tags", ["manual"])
    error = apple_backend_message("flutter_ios_engine", name, backend)
    if error:
        apple_backend_error(name = name, message = error, tags = tags, visibility = kwargs.get("visibility"))
        return
    apple_dynamic_xcframework_import(
        name = name,
        xcframework_imports = _engine_xcframework_select(),
        tags = tags,
        **kwargs
    )

def _ios_resolve_entitlements(
        name,
        entitlements,
        additional_entitlements,
        info_plist_values,
        info_plist_value_files,
        development_language,
        internal_tags):
    """Discovers the Runner entitlements, substitutes variables, and merges additions.

    `base` may legitimately be None here: an iOS app without Xcode
    capabilities ships no entitlements file, and then the additions are the
    entitlements.
    """
    resolved = resolve_ios_entitlements(
        entitlements,
        discovered = "ios/Runner/Runner.entitlements" if native.glob(
            ["ios/Runner/Runner.entitlements"],
            allow_empty = True,
        ) else None,
    )
    if resolved != None:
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

def _ios_discover_app_icons(app_icons, resources):
    """Discovers the asset catalog `flutter create` writes, split for rules_apple.

    `None` means discover, `[]` means ship none: both states are sayable, and
    an app with no catalog at all is the second without having to write it.
    The other sets of the catalog (the launch image, images, colours) are
    compiled with the icon either way; see `asset_catalog.bzl`.
    """
    return discover_asset_catalog("ios/Runner", app_icons, resources, alternate_icons = True)

def _ios_registrant_settings(generated_registrant, exclude_plugins):
    """Groups the plugin-registrant options the app passes down.

    Args:
        generated_registrant: Whether the macro generates the Swift registrant.
        exclude_plugins: Plugin module names left out of the generated registrant.

    Returns:
        A struct with `generated` and `exclude_plugins`.
    """
    return struct(
        generated = generated_registrant,
        exclude_plugins = exclude_plugins,
    )

def _ios_build_frameworks(name, application, patching, engine, registrant, internal_tags):
    """Emits the registrant, intermediates, App.framework and engine targets.

    Args:
        name: The app name; internal targets derive from it.
        application: The flutter_application target.
        patching: Struct of `minimum_os_version` (minimum iOS version) and `allow_non_macho` (binary
            names allowed through unpatched).
        engine: The caller's engine target, or None to generate one.
        registrant: The registrant settings struct.
        internal_tags: Tags for the generated targets.

    Returns:
      The engine target label to link the runner against.
    """

    # 1. Generate iOS Swift plugin registrant. An app that supplies its own
    #    registrant, through `generated_registrant = False` and an
    #    `additional_deps` library, names no target here at all.
    if registrant.generated:
        _flutter_ios_registrant_rule(
            name = "__%s_registrant" % name,
            application = application,
            exclude_plugins = registrant.exclude_plugins,
            tags = internal_tags,
            visibility = ["//visibility:private"],
        )

    # 2. Extract intermediates (AOT dylib + flutter_assets + native_libs).
    _flutter_ios_application(
        name = "__%s_intermediates" % name,
        application = application,
        tags = internal_tags,
        visibility = ["//visibility:private"],
    )

    # 3. Assemble App.framework from the AOT dylib (or debug stub + kernel).
    #    A debug build leaves flutter_assets out of the framework so the
    #    import processor does not re-copy the kernel on every Dart edit.
    _flutter_ios_framework_rule(
        name = "__%s_app_framework" % name,
        application = "__%s_intermediates" % name,
        minimum_os_version = patching.minimum_os_version if patching.explicit_minimum_os_version else "",
        allow_non_macho = patching.allow_non_macho,
        split_debug_assets = True,
        tags = internal_tags,
        visibility = ["//visibility:private"],
    )

    # 4. Wrap App.framework for rules_apple.
    #    In debug mode, bundle_only=True embeds the framework without linking
    #    (the stub binary only exists for rules_apple compatibility and isn't
    #    loaded at runtime — Flutter uses the JIT kernel blob instead).
    # 4a. Read the split debug assets out of the framework's output group
    #     and let the bundle place them at the app root. The strip prefix
    #     is this target's own framework directory, so the directory
    #     arrives as `flutter_assets/...` beside the app binary. An AOT
    #     build's output group is empty and no root copy is added.
    native.filegroup(
        name = "__%s_split_debug_assets" % name,
        srcs = [":__%s_app_framework" % name],
        output_group = "flutter_assets",
        tags = internal_tags,
        visibility = ["//visibility:private"],
    )
    apple_resource_group(
        name = "__%s_split_debug_assets_group" % name,
        structured_resources = [":__%s_split_debug_assets" % name],
        strip_structured_resources_prefixes = [
            "__%s_app_framework/App.framework" % name,
            "__%s_app_framework/kernel" % name,
        ],
        tags = internal_tags,
        visibility = ["//visibility:private"],
    )
    native.filegroup(
        name = "__%s_app_dsyms" % name,
        srcs = [":__%s_app_framework" % name],
        output_group = "dsyms",
        tags = internal_tags,
        visibility = ["//visibility:private"],
    )
    _flutter_ios_dsym_dep_rule(
        name = "__%s_app_dsym_dep" % name,
        target = ":__%s_app_framework" % name,
        tags = internal_tags,
        visibility = ["//visibility:private"],
    )
    apple_dynamic_framework_import(
        name = "__%s_app_bundle" % name,
        framework_imports = ["__%s_app_framework" % name],
        dsym_imports = [":__%s_app_dsyms" % name],
        deps = [":__%s_app_dsym_dep" % name],
        bundle_only = select({Label("@rules_flutter//flutter/private:dbg"): True, "//conditions:default": False}),
        tags = internal_tags,
        visibility = ["//visibility:private"],
    )

    # 5. Import Flutter.xcframework engine — auto-selects debug/release.
    if engine:
        return engine
    flutter_ios_engine(
        name = "__%s_engine" % name,
        tags = internal_tags,
        visibility = ["//visibility:private"],
    )
    return "__%s_engine" % name

def _ios_build_native_frameworks(name, application, patching, internal_tags):
    """Wraps native plugin/native-asset dylibs in .frameworks for bundling.

    Args:
        name: The app name; internal targets derive from it.
        application: The flutter_application target.
        patching: Struct of `minimum_os_version` and `allow_non_macho`.
        internal_tags: Tags for the generated targets.
    """

    # 6. Wrap native plugin/native-asset dylibs in .frameworks for bundling.
    _flutter_ios_native_frameworks_rule(
        name = "__%s_native_frameworks" % name,
        application = application,
        minimum_os_version = patching.minimum_os_version,
        allow_non_macho = patching.allow_non_macho,
        hook_frameworks_embedded = True,
        tags = internal_tags,
        visibility = ["//visibility:private"],
    )

    # 6a. The frameworks of the libraries build hooks built: one tree, the
    #     app's `Frameworks` directory, whose names only the hooks know. It
    #     goes to the app root, stripped of the target's own directory, so it
    #     merges with the `Frameworks` the imported frameworks fill, and
    #     rules_apple signs all of them. An app without hook libraries gets an
    #     empty tree.
    native.filegroup(
        name = "__%s_hook_frameworks" % name,
        srcs = [":__%s_native_frameworks" % name],
        output_group = "hook_frameworks",
        tags = internal_tags,
        visibility = ["//visibility:private"],
    )
    apple_resource_group(
        name = "__%s_hook_frameworks_group" % name,
        structured_resources = [":__%s_hook_frameworks" % name],
        strip_structured_resources_prefixes = [
            "__%s_native_frameworks/%s" % (name, _HOOK_FRAMEWORKS_DIR),
        ],
        tags = internal_tags,
        visibility = ["//visibility:private"],
    )

    # 6b. Expose plugin PrivacyInfo.xcprivacy files for bundling.
    _flutter_ios_privacy_manifests_rule(
        name = "__%s_privacy_manifests" % name,
        application = application,
        tags = internal_tags,
        visibility = ["//visibility:private"],
    )

def _ios_resolve_info_plist(
        name,
        info_plist,
        module_name,
        info_plist_values,
        info_plist_value_files,
        development_language,
        internal_tags):
    """Preprocesses the Info.plist to resolve Xcode and user variables.

    The Flutter build variables stay for `apple_info_plist_version`, which
    sets them from the app's version.
    """
    template = info_plist if info_plist else "ios/Runner/Info.plist"
    _flutter_apple_plist_values_internal(
        name = "__%s_info_plist" % name,
        src = template,
        values = info_plist_values,
        value_files = info_plist_value_files,
        development_language = development_language,
        default_values = {
            # UISceneDelegateClassName is <module>.SceneDelegate: the
            # flutter create SceneDelegate carries no @objc, so its
            # runtime name is module-qualified and must track module_name.
            "PRODUCT_MODULE_NAME": module_name,
        },
        preserve_vars = ["FLUTTER_BUILD_NAME", "FLUTTER_BUILD_NUMBER"],
        tags = internal_tags,
        visibility = ["//visibility:private"],
    )
    return "__%s_info_plist" % name

def _ios_resolve_version(name, application, version, internal_tags, minimum_os_version = "", visibility = None):
    """Returns the app's version, making the default one from the application."""
    return apple_app_version(
        name,
        application,
        version,
        internal_tags,
        platform_type = "ios",
        minimum_os_version = minimum_os_version,
        visibility = visibility,
    )

def _ios_resolve_launch_storyboard(launch_storyboard):
    """Resolves the launch storyboard, discovering the conventional one."""
    if launch_storyboard == False:
        return None
    if not launch_storyboard:
        launch_candidates = native.glob(["ios/Runner/Base.lproj/LaunchScreen.storyboard"], allow_empty = True)
        if launch_candidates:
            return launch_candidates[0]
        return IOS_DEFAULT_LAUNCH_STORYBOARD
    return launch_storyboard

def _ios_dev_infoplists(name, actual_info_plist, internal_tags):
    """Merges the Dart VM service keys into a dev Info.plist and selects it.

    The keys are *merged into* the app's Info.plist rather than passed
    beside it. rules_apple's plisttool hard-fails when two plists
    declare the same key with different values, so an app declaring
    its own NSLocalNetworkUsageDescription — the documented way to
    request iOS 14+ Local Network Privacy, and the key a LAN app
    needs in release — could not build in `-c dbg` at all. The
    supplement merge keeps the app's own values and unions its
    NSBonjourServices with `_dartVmService._tcp`.

    A device build's base is the app's Info.plist with
    `UIRequiredDeviceCapabilities = [arm64]` added where the app does not
    declare the key (`add-absent`: an app's own value stays whole); a
    simulator build's base is the app's Info.plist itself.
    """
    write_file(
        name = "__%s_device_capabilities" % name,
        out = "__%s_DeviceCapabilities.plist" % name,
        content = _DEVICE_CAPABILITIES,
        tags = internal_tags,
        visibility = ["//visibility:private"],
    )
    _flutter_plist_merge(
        name = "__%s_info_plist_device" % name,
        base = actual_info_plist,
        additions = [":__%s_device_capabilities" % name],
        mode = "add-absent",
        output_basename = "Info.plist",
        tags = internal_tags,
        visibility = ["//visibility:private"],
    )
    native.alias(
        name = "__%s_info_plist_base" % name,
        actual = select({
            _DEVICE: ":__%s_info_plist_device" % name,
            "//conditions:default": actual_info_plist,
        }),
        tags = internal_tags,
        visibility = ["//visibility:private"],
    )
    _flutter_plist_merge(
        name = "__%s_info_plist_dev" % name,
        base = ":__%s_info_plist_base" % name,
        additions = [_DART_VM_SERVICE_PLIST],
        mode = "supplement",
        output_basename = "Info.plist",
        tags = internal_tags,
        visibility = ["//visibility:private"],
    )
    return select({
        "@rules_flutter//flutter:release": [":__%s_info_plist_base" % name],
        "//conditions:default": ["__%s_info_plist_dev" % name],
    })

def _ios_build_runner(name, runner):
    """Aggregates Apple plugins and builds the runner swift_library.

    Args:
        name: The app name; internal targets derive from it.
        runner: Struct with `application`, `engine_target`, `discovered`
            (runner sources/bridging plan from `discover_apple_runner_sources`),
            `registrant_srcs` (the generated registrant, or none), `copts`
            (the caller's `swift_copts`, left unset when empty), `module_name`,
            `deps` (extra runner deps), `runner_provided_plugins` (pub packages
            whose Apple plugin libraries the aggregator leaves out),
            `exclude_plugins` (pub packages left out of both the
            registrant and the aggregator), `internal_tags`, and
            `discovered_main_storyboard`.
    """
    _flutter_apple_plugins_aggregator(
        name = "__%s_apple_plugins" % name,
        application = runner.application,
        platform = "ios",
        exclude_plugins = runner.exclude_plugins,
        runner_provided_plugins = runner.runner_provided_plugins,
        tags = runner.internal_tags,
        visibility = ["//visibility:private"],
    )
    _flutter_ios_dsym_dep_rule(
        name = "__%s_engine_dsym_dep" % name,
        target = runner.engine_target,
        tags = runner.internal_tags,
        visibility = ["//visibility:private"],
    )

    objc_deps = emit_apple_runner_objc(
        name = name,
        runner_dir = "ios/Runner",
        discovered = runner.discovered,
        deps = [
            runner.engine_target,
            "__%s_apple_plugins" % name,
        ] + runner.deps,
        internal_tags = runner.internal_tags,
    )
    if runner.discovered.bridging_copts:
        effective_copts = runner.discovered.bridging_copts + runner.copts
    else:
        effective_copts = runner.copts

    swift_library(
        name = "__%s_runner" % name,
        srcs = runner.discovered.swift_srcs + runner.registrant_srcs,
        data = runner.discovered_main_storyboard,
        module_name = runner.module_name,
        # An empty `swift_copts` leaves the attribute unset, so the
        # runner `swift_library` an app declares today is unchanged.
        # Only a caller's flags or an auto-discovered bridging header add it.
        copts = effective_copts if effective_copts else None,
        tags = runner.internal_tags,
        visibility = ["//visibility:private"],
        deps = [
            runner.engine_target,
            "__%s_engine_dsym_dep" % name,
            "__%s_apple_plugins" % name,
        ] + objc_deps + runner.deps,
    )

_SKIP_SIM_CODESIGN = "apple.skip_codesign_simulator_bundles"

def _ios_rules_apple_features(kwargs):
    """Returns the `features` for the rules_apple bundle, with the debug default.

    A `-c dbg` build enables rules_apple's `apple.skip_codesign_simulator_bundles`
    (rules_apple applies it to simulator bundles only, so device signing is
    untouched); other modes keep the caller's list. The caller's features follow
    the default, so `-apple.skip_codesign_simulator_bundles` wins, and a caller
    who lists the feature already gets it once.

    Args:
        kwargs: The macro's pass-through attributes, read for `features`.

    Returns:
        The `features` value for `ios_application`.
    """
    caller = kwargs.get("features", [])
    if type(caller) == "list" and _SKIP_SIM_CODESIGN in caller:
        return caller
    return select({
        Label("@rules_flutter//flutter/private:dbg"): [_SKIP_SIM_CODESIGN] + caller,
        "//conditions:default": caller,
    })

def _ios_emit_rules_apple_bundle(name, bundle):
    """Emits the final rules_apple ios_application bundle target.

    Args:
        name: The app target name.
        bundle: The final bundle's settings struct.
    """
    kwargs = dict(bundle.kwargs)
    kwargs["features"] = _ios_rules_apple_features(kwargs)

    # A debug build carries the split flutter_assets at the app root; an AOT
    # build keeps them inside App.framework and gets no root copy.
    root_assets = select({
        Label("@rules_flutter//flutter/private:dbg"): ["__%s_split_debug_assets_group" % name],
        "//conditions:default": [],
    })
    ios_application(
        name = name,
        bundle_id = bundle.bundle_id,
        bundle_name = bundle.display_name,
        entitlements = bundle.entitlements,
        families = bundle.families,
        minimum_os_version = bundle.minimum_os_version,
        infoplists = bundle.selected_infoplists,
        version = bundle.version,
        launch_storyboard = bundle.actual_launch_storyboard,
        provisioning_profile = bundle.provisioning_profile,
        app_icons = bundle.app_icons,
        resources = bundle.resources + ["__%s_privacy_manifests" % name, "__%s_hook_frameworks_group" % name] + root_assets,
        deps = [
            "__%s_runner" % name,
            "__%s_app_bundle" % name,
            "__%s_native_frameworks" % name,
        ] + bundle.additional_deps,
        tags = bundle.tags,
        visibility = bundle.visibility,
        **kwargs
    )

def _ios_analysis_error_impl(ctx):
    """Fails analysis with the error the macro selected."""
    fail(ctx.attr.message)

_ios_analysis_error = rule(
    implementation = _ios_analysis_error_impl,
    attrs = {
        "message": attr.string(
            mandatory = True,
            doc = "The analysis-time failure text, including the app target's name.",
        ),
    },
    doc = "Stands in for a bundle target that cannot be built, failing analysis with a named error.",
)

def _ios_attribute_error(name, registrant):
    """Returns the analysis error for a registrant conflict, if any.

    `exclude_plugins` edits the registrant the macro generates, so it cannot
    be combined with `generated_registrant = False`.

    Args:
        name: The app target name, for the error message.
        registrant: The registrant settings struct.

    Returns:
        The conflict message, or None when the attributes do not conflict.
    """
    if not registrant.generated and registrant.exclude_plugins:
        return (
            "flutter_ios_app: %s: 'generated_registrant' = False conflicts with 'exclude_plugins'; " +
            "exclude_plugins only edits a registrant the macro does not generate"
        ) % name
    return None

def _ios_unsigned_error(name, signing):
    """Returns the analysis-time failure an unsigned build must raise, if any.

    A rules_apple device build always requires a `provisioning_profile`, so an
    unsigned one is refused with a named analysis error instead of reaching
    rules_apple's own failure.

    Args:
        name: The app target name, for the error message.
        signing: Whether the app is code signed.

    Returns:
        The analysis-time failure message for an unsigned build, or None.
    """
    if signing:
        return None
    return (
        "%s: cannot build this app unsigned: rules_apple requires a 'provisioning_profile' " +
        "for every device build, and it has no unsigned device bundle"
    ) % name

def _ios_emit_error(name, meta, kwargs, message):
    """Emits the failing target that stands in for an unbuildable app.

    Args:
        name: The app target name.
        meta: The bundle context, carrying tags and visibility.
        kwargs: Pass-through attributes, read for `testonly`.
        message: The analysis-time error text.
    """
    _ios_analysis_error(
        name = name,
        message = message,
        tags = meta.tags,
        visibility = meta.visibility,
        testonly = kwargs.get("testonly", False),
    )

def _ios_model_error(name, apple_model, minimum_os_version, pod_linkage):
    """Returns the analysis error for an app whose pinned CocoaPods model it cannot use, if any.

    Args:
        name: The app target name, for the error message.
        apple_model: The pin's settings struct, or None for an app without a model.
        minimum_os_version: The app's minimum iOS version.
        pod_linkage: The caller's `pod_linkage`.

    Returns:
        The message, or None.
    """
    if pod_linkage not in (None, "static"):
        return "flutter_ios_app: %s: pod_linkage must be None or \"static\", got %r" % (name, pod_linkage)
    if not apple_model:
        if pod_linkage:
            return "flutter_ios_app: %s: 'pod_linkage' needs 'apple_model'; an app without a pinned model has no pods" % name
        return None
    if apple_model.minimum_os_version != minimum_os_version:
        return (
            "flutter_ios_app: %s: minimum_os_version is %s, and the pods of %s are built for iOS %s, " +
            "the deployment target of the Podfile. Leave minimum_os_version out (the pin's flutter_ios_app " +
            "takes the Podfile's), or change the Podfile's platform and pin again."
        ) % (name, minimum_os_version, apple_model.model, apple_model.minimum_os_version)
    return None

def _ios_model_application(name, application, apple_model, exclude_plugins, internal_tags):
    """Puts the app's Dart side into the configuration of a pinned CocoaPods model.

    There a plugin package brings no Apple library of its own: the model's pods are the plugins'
    native side. The target also checks the model against the app's plugins.

    Args:
        name: The app name; the internal target derives from it.
        application: The flutter_application target.
        apple_model: The pin's settings struct.
        exclude_plugins: Plugins the registrant leaves out.
        internal_tags: Tags for the generated target.

    Returns:
        The label the app's other internal targets take as their application.
    """
    _flutter_ios_model_application_rule(
        name = "__%s_model_application" % name,
        application = application,
        exclude_plugins = exclude_plugins,
        model = apple_model.model,
        pin_command = apple_model.pin_command,
        plugins = apple_model.plugins,
        plugins_without_pod = apple_model.plugins_without_pod,
        tags = internal_tags,
        visibility = ["//visibility:private"],
    )
    return ":__%s_model_application" % name

def _ios_bundle_context(name, app_name, backend, signing, kwargs):
    """Resolves the display name, tags, visibility and the backend and signing errors.

    Args:
        name: The app target name.
        app_name: The caller's display name, or None to use `name`.
        backend: Apple bundling backend.
        signing: Whether the app is code signed.
        kwargs: Pass-through attributes to `ios_application`.

    Returns:
        A struct with the resolved `display_name`, `tags`, `internal_tags`,
        `visibility` and the `unsigned_error` analysis message, if any: the
        removed `xtool` backend's, or that of an unsigned build.
    """
    display_name = app_name or name
    tags = kwargs.pop("tags", ["manual"])
    internal_tags = tags if "manual" in tags else tags + ["manual"]
    visibility = kwargs.pop("visibility", None)
    unsigned_error = apple_backend_message("flutter_ios_app", name, backend, kwargs) or _ios_unsigned_error(name, signing)
    return struct(
        display_name = display_name,
        tags = tags,
        internal_tags = internal_tags,
        visibility = visibility,
        unsigned_error = unsigned_error,
    )

def flutter_ios_app_hidden_attr_error(name, kwargs):
    """Returns an error message if `kwargs` sets hidden `apple_model` or `pod_linkage`.

    Args:
        name: The `flutter_ios_app` target name.
        kwargs: Keyword arguments passed to `flutter_ios_app`.

    Returns:
        An error string, or `None` when no hidden attribute was passed.
    """
    for hidden in ("apple_model", "pod_linkage"):
        if hidden in kwargs:
            return (
                "flutter_ios_app: %s: `%s` is internal; load `flutter_ios_app` from `@apple_model//:defs.bzl` to use a pinned CocoaPods model" %
                (name, hidden)
            )
    return None

def flutter_ios_app(
        name,
        application,
        bundle_id,
        families = ["iphone", "ipad"],
        app_name = None,
        minimum_os_version = None,
        info_plist = None,
        info_plist_values = {},
        info_plist_value_files = {},
        development_language = "en",
        version = None,
        launch_storyboard = None,
        entitlements = None,
        additional_entitlements = [],
        provisioning_profile = None,
        signing = True,
        app_icons = None,
        accent_color = None,
        runner_resources = None,
        resources = [],
        runner_deps = [],
        srcs = None,
        engine = None,
        exclude_plugins = [],
        runner_provided_plugins = [],
        generated_registrant = True,
        swift_copts = [],
        additional_deps = [],
        allow_non_macho = [],
        backend = "rules_apple",
        **kwargs):
    """Builds a Flutter iOS .app bundle from a flutter_application target.

    Discovers runner files from the conventional `ios/Runner/` directory
    (as generated by `flutter create --platforms=ios .`) and wires up all
    internal targets automatically.

    Prerequisites — the package must contain:
        - `ios/Runner/**/*.swift` (AppDelegate, SceneDelegate, etc.; `.m`, `.mm`,
          `.c`, `.h`, and `Runner-Bridging-Header.h` under `ios/Runner/` are
          also compiled automatically)
    Generate these with: `flutter create --platforms=ios .`

    The app's Flutter flavor is the one its `application` was declared with:
    `flutter_ios_app` has no `flavor` attribute, and the app's Dart compile
    (`-DFLUTTER_APP_FLAVOR`), assets and shaders all come from `application`.
    Declare one `flutter_application` per flavor and one `flutter_ios_app` over
    each; there is no second way to set the flavor.

    Simulator builds need no code signing. Device builds require
    `provisioning_profile`: rules_apple adds a provisioning-profile step to
    every device build, so without a profile `ios_application` fails at
    analysis with "The provisioning_profile attribute must be set for device
    builds on this platform (ios)". `signing = False` is refused at analysis
    for the same reason. See the README's "Running an iOS example on a physical
    device" for how to obtain a profile without an Xcode project.

    Non-release builds carry two extra `Info.plist` keys —
    `NSBonjourServices` and `NSLocalNetworkUsageDescription` — so the engine
    can advertise the Dart VM service over mDNS, matching flutter_tools'
    `xcode_backend.dart`. Release builds drop them, which is correct: they
    exist for the debugger, not for the app. An app that needs iOS 14+ Local
    Network Privacy for *itself* must declare `NSLocalNetworkUsageDescription`
    (and its own `NSBonjourServices`) in `ios/Runner/Info.plist`, where it
    survives into release; the macro merges the VM service keys into that
    plist rather than beside it, so the app's own values win and its Bonjour
    service list is preserved.

    Args:
        name: Target name (Bazel identifier). The runner's Swift module name
            is derived from it, so it must be a bare Swift identifier.
        application: A `flutter_application` target (required). Its flavor is
            the iOS app's flavor; declare one `flutter_application` and one
            `flutter_ios_app` per flavor, as there is no second way to set it.
        bundle_id: CFBundleIdentifier (required — rules_apple constraint).
        families: Device families. Defaults to `["iphone", "ipad"]`, as
            `flutter create`'s project (`TARGETED_DEVICE_FAMILY = "1,2"`).
            `["iphone"]` builds an iPhone-only app, which runs in a small
            window on iPadOS. The App Store does not let an app that
            supported iPad drop it later. With `"ipad"` (or a `select()`),
            the template's 76x76@1x iPad icon is left out of a copy of the
            icon set, as actool rejects it through rules_apple; see
            `ipad_app_icon.bzl`.
        app_name: User-facing display name. Defaults to name.
        minimum_os_version: Minimum iOS version. Defaults to `IOS_MINIMUM_OS_VERSION`.
        info_plist: Override conventional ios/Runner/Info.plist. The macro
            substitutes `$(PRODUCT_MODULE_NAME)` with the runner's module name
            (unless overridden in `info_plist_values`); an overriding plist
            that spells `UISceneDelegateClassName` out as `Runner.SceneDelegate`
            will not find the scene delegate. Keep the `$(PRODUCT_MODULE_NAME)`
            variable, or write `<name>.SceneDelegate`. A device build adds
            `UIRequiredDeviceCapabilities = [arm64]`, as Xcode does, unless
            the plist declares that key; a declared value is kept as it is.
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
        launch_storyboard: Override launch storyboard. Defaults to
            ios/Runner/Base.lproj/LaunchScreen.storyboard.
        entitlements: Override entitlements wiring. By default the macro
            auto-discovers `ios/Runner/Runner.entitlements` and forwards
            it to `ios_application`. Unlike macOS (where flutter create
            always emits the entitlements files), iOS only ships
            Runner.entitlements when capabilities are enabled in Xcode;
            its absence is a valid, capability-less app and the macro
            ships nothing rather than synthesizing a default. Pass `False`
            to ship none although the file exists — a device build is
            signed against a profile, and an entitlement the profile does
            not grant fails it: `aps-environment`, which Xcode writes when
            Push is enabled, cannot be granted by a team wildcard profile
            at all. rules_apple reports that as "uses entitlements with
            the ... key, but the profile does not have this key", which
            names the profile and not the file — and the file is in the
            build because it is on disk, not because anyone named it.
        additional_entitlements: Entitlement plist files merged into the
            base entitlements in **every** compilation mode — the additive
            seam for an app that needs one more `com.apple.security.*` key
            without taking over `ios/Runner/Runner.entitlements`. A key the
            base already declares with the same value is deduped; a
            different value is a hard error naming the key and both files.
            Works when the app ships no entitlements file at all, in which
            case the additions become the entitlements. When given as a list,
            placeholders in each file are substituted using
            `info_plist_values` / `info_plist_value_files`; a `select()` value
            is forwarded unmodified to the merge step (wrap selected targets
            with `flutter_apple_plist_values` if they contain placeholders).
        provisioning_profile: A `.mobileprovision` file (usually a
            `local_provisioning_profile` target) to sign a device build
            with. Required for device builds (`--ios_multi_cpus=arm64`) and
            unused by simulator builds.
        signing: Whether to code sign the bundle. Defaults to `True`, which
            keeps the `provisioning_profile` requirement for a device build.
            `False` is refused at analysis: rules_apple's device pipeline
            always requires a `provisioning_profile`.
        app_icons: The app icon, as the files of an `.appiconset` or of an
            Icon Composer `.icon` bundle. Defaults to what Xcode takes from
            the tree `flutter create` writes: `ios/Runner/AppIcon.icon` when
            that folder exists (Xcode 26 or newer), else
            `ios/Runner/Assets.xcassets/AppIcon.appiconset`. Other icon sets
            of the catalog are left out, so that a dev or staging icon does
            not become an alternate icon of the store app; a catalog with
            icon sets but no `AppIcon` gives no icon. Each set left out
            gets a load-time warning that says how to use it. To ship alternate icons, pass every set here
            with `primary_app_icon`. Pass `[]` to ship no icon. rules_apple
            refuses an `.appiconset` and a `.icon` bundle together, so name
            exactly one kind. Every other set of `ios/Runner/Assets.xcassets`
            (the launch image, images, colours, data) is compiled into
            `Assets.car` whatever this says; a file of it whose path is also
            a string in `resources` is taken once.
        accent_color: The name of a colour set in the app's asset catalog
            to use as the app's accent colour (Xcode's
            `ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME`, which
            `flutter create`'s project does not set). Adds
            `NSAccentColorName` to the Info.plist, as actool's
            `--accent-color` does.
        runner_resources: The Runner files Xcode copies into the app besides
            code, plists and the asset catalog. `None` (the default) takes
            what `ios/Runner` has of `*.lproj/*.strings`,
            `*.lproj/*.stringsdict`, `*.xcstrings`, `PrivacyInfo.xcprivacy`
            and `GoogleService-Info.plist`, and warns at load time about
            other files in a `*.lproj` folder or another sub folder (not
            the asset catalog, `AppIcon.icon` or `.xcconfig` files). A list takes exactly those
            files (`[]`: none), such as one `GoogleService-Info.plist` per
            flavor. `.lproj` folders stay folders; the other files go to
            the app root. A discovered file is left out when a string in
            `resources` names a file for the same place in the bundle (the
            same name, in the same `.lproj` folder), with a warning, so an older BUILD file
            that lists `ios/config/prod/GoogleService-Info.plist` keeps
            working. The macro cannot see the files behind a label or a
            `select()` in `resources`: the same file twice is bundled once,
            two different files for one place fail the build in rules_apple
            ("Multiple files would be placed at ..."); set
            `runner_resources = []` then.
        resources: Extra resources. Main.storyboard is wired separately,
            through the runner library, so that ibtool resolves its classes
            against the runner's module. Resources passed here are compiled
            against the app target's name instead, which is not a module any
            target produces — so a storyboard listed here cannot reference the
            runner's Swift classes (an `@objc` class name works regardless).
        runner_deps: Extra `swift_library` labels to link into the runner, so
            the runner's sources can `import` them and the binary carries
            their code. Added to the generated `__<name>_runner` library's
            `deps`; `deps` itself is the macro's and cannot be passed through
            **kwargs. For App Intents, pass the library here *and* to
            rules_apple's `app_intents` (which passes through **kwargs):
            `app_intents` only extracts the metadata, it does not link.
        srcs: Override conventional `ios/Runner/**/*.swift` runner sources (also
            disables automatic Objective-C/bridging discovery under `ios/Runner/`).
        engine: Override default `@flutter_ios_engine//:engine` target.
        exclude_plugins: Plugin module names to leave out of the app:
            their native libraries are not compiled, not linked and not
            registered. A name that is not a native iOS plugin of the
            application is an error, listing the valid names. iOS-only:
            the Android, Linux, macOS and Windows registrants always
            register every collected native plugin. It only edits a
            registrant the macro generates, so combining it with
            `generated_registrant = False` is an analysis error naming both.
        runner_provided_plugins: Pub package names of plugins whose native
            code the runner provides itself, from its own CocoaPods for
            example, in `runner_deps` or `additional_deps`. Their Apple
            plugin libraries from the pub hub are neither built nor linked;
            the registrant still registers them. A name that is no iOS
            plugin library of the application is an error, listing the
            valid names.
        generated_registrant: Whether the macro generates the Swift plugin
            registrant and wires it into the app. Defaults to `True`, which
            is the behaviour every existing app already has. `False` defines
            no `__<name>_registrant` target and adds no registrant source to
            the runner: the app supplies its own registrant library through
            `additional_deps`, as an Objective-C app with an
            `AppDelegate.m` does.
        swift_copts: Extra flags for the generated runner `swift_library`,
            appended after the flags the macro sets itself. Use it for an
            Objective-C bridging header (`-import-objc-header`) or any other
            flag the app's own sources need. A file a flag names is given
            by its path from the workspace root (`"-import-objc-header",
            "app/Runner-Bridging-Header.h"` for a header in package `app`),
            and must also be an input of the runner, for example through a
            target listed in `runner_deps`, because an undeclared input fails
            the sandbox. `$(execpath ...)` does not expand here: the file is
            not a prerequisite of the runner's `copts`.
        additional_deps: Extra labels appended to the final bundle's `deps`,
            after the runner, `App.framework` and the native frameworks. An
            `objc_library` that implements the app's own registrant belongs here: it is
            linked into the app, not into the runner. This is separate from
            `runner_deps`, which adds libraries the runner's own sources
            import.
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
        **kwargs: Passed through to `ios_application`. The macro sets
            `bundle_id`, `bundle_name`, `entitlements`, `families`,
            `minimum_os_version`, `infoplists`, `version`,
            `launch_storyboard`, `resources`, `provisioning_profile`,
            `app_icons`, `deps` and `tags` itself, so passing any of those
            here is a duplicate-keyword error — use the named parameter
            instead.
    """
    err = flutter_ios_app_hidden_attr_error(name, kwargs)
    if err:
        fail(err)
    flutter_ios_app_for_model(
        name = name,
        application = application,
        bundle_id = bundle_id,
        families = families,
        app_name = app_name,
        minimum_os_version = minimum_os_version,
        info_plist = info_plist,
        info_plist_values = info_plist_values,
        info_plist_value_files = info_plist_value_files,
        development_language = development_language,
        version = version,
        launch_storyboard = launch_storyboard,
        entitlements = entitlements,
        additional_entitlements = additional_entitlements,
        provisioning_profile = provisioning_profile,
        signing = signing,
        app_icons = app_icons,
        accent_color = accent_color,
        runner_resources = runner_resources,
        resources = resources,
        runner_deps = runner_deps,
        srcs = srcs,
        engine = engine,
        exclude_plugins = exclude_plugins,
        runner_provided_plugins = runner_provided_plugins,
        generated_registrant = generated_registrant,
        swift_copts = swift_copts,
        additional_deps = additional_deps,
        allow_non_macho = allow_non_macho,
        backend = backend,
        **kwargs
    )

def flutter_ios_app_for_model(
        name,
        application,
        bundle_id,
        families = ["iphone", "ipad"],
        app_name = None,
        minimum_os_version = None,
        info_plist = None,
        info_plist_values = {},
        info_plist_value_files = {},
        development_language = "en",
        version = None,
        launch_storyboard = None,
        entitlements = None,
        additional_entitlements = [],
        provisioning_profile = None,
        signing = True,
        app_icons = None,
        accent_color = None,
        runner_resources = None,
        resources = [],
        runner_deps = [],
        srcs = None,
        engine = None,
        exclude_plugins = [],
        runner_provided_plugins = [],
        generated_registrant = True,
        swift_copts = [],
        additional_deps = [],
        allow_non_macho = [],
        backend = "rules_apple",
        apple_model = None,
        pod_linkage = None,
        **kwargs):
    """Internal entry point for `flutter_ios_app` with pinned `apple_model` and `pod_linkage`.

    Args:
        name: Name of the iOS application target.
        application: Label of a `flutter_application` target.
        bundle_id: Reverse-DNS bundle identifier.
        families: Supported device families.
        app_name: Display name override.
        minimum_os_version: Minimum iOS deployment target.
        info_plist: Custom Info.plist label.
        info_plist_values: Placeholder variable values for `Info.plist` and entitlements.
        info_plist_value_files: File-backed placeholder variable values for `Info.plist` and entitlements.
        development_language: Replacement for `$(DEVELOPMENT_LANGUAGE)`.
        version: Version target or `.json` file label.
        launch_storyboard: LaunchScreen.storyboard label override.
        entitlements: Entitlements plist label.
        additional_entitlements: Extra entitlement plist labels.
        provisioning_profile: Provisioning profile label.
        signing: Whether code signing is enabled.
        app_icons: AppIcon `.xcassets` files.
        accent_color: Accent colour set name in the asset catalog.
        runner_resources: Runner resource files to copy into the app.
        resources: Extra bundle resources.
        runner_deps: Extra Swift libraries linked into the runner.
        srcs: Swift runner sources override.
        engine: Engine target override.
        exclude_plugins: Plugin names omitted from the generated registrant.
        runner_provided_plugins: Plugin names whose native side comes from the runner.
        generated_registrant: Whether to generate the Swift plugin registrant.
        swift_copts: Extra Swift compiler flags for the runner library.
        additional_deps: Extra deps appended to the final bundle.
        allow_non_macho: Binary/framework names allowed unpatched.
        backend: Apple bundling backend (`"rules_apple"`, `"xtool"` is removed).
        apple_model: Pinned CocoaPods model struct from `@apple_model`.
        pod_linkage: Pod linkage override (`None` or `"static"`).
        **kwargs: Passed through to the underlying bundle rule.
    """

    # The file attributes as given, before the macro resolves them: Runner
    # files they name need no "not bundled" warning.
    used_files = [
        info_plist,
        info_plist_value_files,
        version,
        launch_storyboard,
        entitlements,
        additional_entitlements,
        provisioning_profile,
        app_icons,
        resources,
        runner_deps,
        srcs,
        engine,
        additional_deps,
        dict(kwargs),
    ]
    explicit_minimum_os_version = minimum_os_version != None
    if minimum_os_version == None:
        minimum_os_version = IOS_MINIMUM_OS_VERSION
    meta = _ios_bundle_context(name, app_name, backend, signing, kwargs)
    validate_minimum_os_version("flutter_ios_app", name, minimum_os_version, _IOS_MINIMUM_OS_VERSION, "iOS")
    registrant = _ios_registrant_settings(generated_registrant, exclude_plugins)
    error = (
        meta.unsigned_error or
        _ios_attribute_error(name, registrant) or
        _ios_model_error(name, apple_model, minimum_os_version, pod_linkage)
    )
    if error:
        _ios_emit_error(name, meta, kwargs, error)
        return
    if apple_model:
        # The pods are the plugins' native side: the runner sees the aggregate target of the
        # Podfile; in debug what CocoaPods links dynamically is embedded as frameworks, in profile
        # and release (and with `pod_linkage = "static"`) every pod is in the app binary.
        application = _ios_model_application(name, application, apple_model, exclude_plugins, meta.internal_tags)
        runner_deps = runner_deps + [apple_model.aggregate]
        if pod_linkage != "static":
            kwargs["frameworks"] = kwargs.get("frameworks", []) + apple_model.frameworks

    module_name = runner_module_name("flutter_ios_app", name)

    # target_compatible_with doesn't work on ios_application (it transitions to
    # iOS platform, so macOS constraints would fail). Users should put
    # target_compatible_with on build_test instead.
    kwargs.pop("target_compatible_with", None)

    # Auto-discover ios/Runner/Runner.entitlements if the user hasn't
    # passed one. Its absence is convention-matching (no-capabilities
    # apps don't have an entitlements file); rules_apple's signing
    # pipeline still injects `get-task-allow=true` for debug builds.
    # `False` ships none although the file exists — see
    # `resolve_ios_entitlements` for the device build that needs it.
    entitlements = _ios_resolve_entitlements(
        name,
        entitlements,
        additional_entitlements,
        info_plist_values,
        info_plist_value_files,
        development_language,
        meta.internal_tags,
    )

    # The app icon: the conventional catalog `flutter create` writes, unless
    # the caller named something else. Discovered for the same reason the
    # entitlements and the launch storyboard are — the scaffold is the app's
    # answer until it says otherwise — and leaving it undiscovered meant every
    # Bazel-built Flutter app shipped the generic icon while the sixteen PNGs
    # `flutter create` left behind were read by nothing.
    #
    # `None` means discover, `[]` means ship none: both states are sayable, and
    # an app with no catalog at all is the second without having to write it.
    catalog = _ios_discover_app_icons(app_icons, resources)
    app_icons = catalog.app_icons
    accent_plists = accent_color_plist(name, accent_color, catalog.resources, resources, meta.internal_tags)
    discovered_runner = discover_apple_runner_sources(
        "ios/Runner",
        srcs,
        swift_copts = swift_copts,
        generated_registrant = generated_registrant,
    )
    runner_files = discover_runner_resources(
        "ios/Runner",
        handled = ["ios/Runner/Base.lproj/Main.storyboard", "ios/Runner/Base.lproj/LaunchScreen.storyboard"],
        runner_resources = runner_resources,
        resources = resources,
        used = used_files + [discovered_runner.all_files],
    )
    if app_icons != None and (type(app_icons) != "list" or app_icons) and (
        type(families) != "list" or "ipad" in families
    ):
        # A select() of families cannot be read here: copy the set either way.
        # Every file of an asset catalog moves with it: actool reads whole
        # catalog folders and would see the source set too.
        catalog_resources = catalog.resources
        caller_resources = catalog.caller_resources
        if type(caller_resources) == "list":
            catalog_resources = catalog_resources + [r for r in caller_resources if type(r) == "string" and ".xcassets/" in r]
            caller_resources = [r for r in caller_resources if type(r) != "string" or ".xcassets/" not in r]
        flutter_ipad_app_icons(
            name = "__%s_ipad_app_icons" % name,
            srcs = app_icons,
            resources = catalog_resources,
            tags = meta.internal_tags,
            visibility = ["//visibility:private"],
        )
        native.filegroup(
            name = "__%s_ipad_catalog" % name,
            srcs = [":__%s_ipad_app_icons" % name],
            output_group = "resources",
            tags = meta.internal_tags,
            visibility = ["//visibility:private"],
        )
        app_icons = [":__%s_ipad_app_icons" % name]
        catalog = struct(caller_resources = caller_resources, resources = [":__%s_ipad_catalog" % name])

    # -- Internal targets (all __{name}_ prefixed) --

    patching = struct(
        minimum_os_version = minimum_os_version,
        explicit_minimum_os_version = explicit_minimum_os_version,
        allow_non_macho = allow_non_macho,
    )
    engine_target = _ios_build_frameworks(name, application, patching, engine, registrant, meta.internal_tags)
    _ios_build_native_frameworks(name, application, patching, meta.internal_tags)

    # 7. Discover runner Swift/Objective-C sources and build swift_library.
    runner = struct(
        application = application,
        engine_target = engine_target,
        discovered = discovered_runner,
        registrant_srcs = ["__%s_registrant" % name] if generated_registrant else [],
        copts = swift_copts,
        module_name = module_name,
        deps = runner_deps,
        exclude_plugins = exclude_plugins,
        runner_provided_plugins = runner_provided_plugins,
        internal_tags = meta.internal_tags,
        discovered_main_storyboard = native.glob(["ios/Runner/Base.lproj/Main.storyboard"], allow_empty = True),
    )
    _ios_build_runner(name, runner)

    # 8. Info.plist — preprocess to resolve Xcode variables that rules_apple
    #    doesn't handle.
    actual_info_plist = _ios_resolve_info_plist(
        name,
        info_plist,
        module_name,
        info_plist_values,
        info_plist_value_files,
        development_language,
        meta.internal_tags,
    )

    # 9. Version — make the default version from the application if not provided.
    version = _ios_resolve_version(name, application, version, meta.internal_tags, minimum_os_version = minimum_os_version, visibility = meta.visibility)
    actual_info_plist = apple_info_plist_version(name, actual_info_plist, version, meta.internal_tags)

    # 10. Dart VM service keys for debug/profile builds — required for the
    #      Flutter engine to register the VM service via mDNS. Matches
    #      flutter_tools' xcode_backend.dart, which only adds them for
    #      non-release configurations.
    #
    #      These are *merged into* the app's Info.plist rather than passed
    #      beside it. rules_apple's plisttool hard-fails when two plists
    #      declare the same key with different values, so an app declaring
    #      its own NSLocalNetworkUsageDescription — the documented way to
    #      request iOS 14+ Local Network Privacy, and the key a LAN app
    #      needs in release — could not build in `-c dbg` at all. The
    #      supplement merge keeps the app's own values and unions its
    #      NSBonjourServices with `_dartVmService._tcp`.
    selected_infoplists = _ios_dev_infoplists(name, actual_info_plist, meta.internal_tags)

    # 11. Final bundle target.
    bundle = struct(
        display_name = meta.display_name,
        bundle_id = bundle_id,
        families = families,
        minimum_os_version = minimum_os_version,
        version = version,
        selected_infoplists = selected_infoplists + accent_plists,
        actual_launch_storyboard = _ios_resolve_launch_storyboard(launch_storyboard),
        app_icons = app_icons,
        resources = catalog.caller_resources + catalog.resources + runner_files,
        entitlements = entitlements,
        provisioning_profile = provisioning_profile,
        additional_deps = additional_deps,
        tags = meta.tags,
        visibility = meta.visibility,
        kwargs = kwargs,
    )
    _ios_emit_rules_apple_bundle(name, bundle)
    declare_apple_app_symbols(
        name,
        meta.tags,
        meta.visibility,
        testonly = kwargs.get("testonly", False),
    )
