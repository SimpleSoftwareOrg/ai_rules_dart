"""Aggregates Apple plugin libraries from a Flutter application's
transitive dep graph into a single CcInfo + SwiftInfo target so the
runner's swift_library can depend on it.
"""

load("@rules_apple//apple:providers.bzl", "AppleFrameworkImportInfo", "apple_provider")

# `resources.merge_providers` is how rules_apple itself merges the `AppleResourceInfo` of its deps; there is no
# public equivalent.
# buildifier: disable=bzl-visibility
load("@rules_apple//apple/internal:resources.bzl", "resources")

# buildifier: disable=bzl-visibility
load("@rules_apple//apple/internal/aspects:framework_provider_aspect.bzl", "framework_provider_aspect")
load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load("@rules_cc//cc/common:objc_info.bzl", "ObjcInfo", "new_objc_provider")
load("@rules_swift//swift:swift.bzl", "SwiftInfo", "swift_clang_module_aspect")
load("//flutter:providers.bzl", "FlutterApplePluginInfo", "FlutterApplicationInfo")
load("//flutter/private:flutter_apple_plugin_refused.bzl", "apple_plugins_refused_error")
load("//flutter/private:flutter_macos_missing_pods.bzl", "macos_missing_pods_error")
load("//flutter/private:macos_one_cpu.bzl", "MACOS_ONE_CPU_ATTR")

visibility(["//flutter/..."])

def _append_unique(acc, values):
    """Appends each value not already present, preserving first-seen order."""
    for value in values:
        if value not in acc:
            acc.append(value)

_RESOURCE_BUCKETS = (
    "alternate_icons",
    "asset_catalogs",
    "datamodels",
    "infoplists",
    "metals",
    "mlmodels",
    "plists",
    "pngs",
    "processed",
    "storyboards",
    "strings",
    "texture_atlases",
    "unprocessed",
    "xcstrings",
    "xibs",
)

def _check_duplicate_resource_bundles(resource_info, label):
    """Fails analysis when two distinct targets produce the same `.bundle` directory."""
    seen = {}
    for bucket_name in _RESOURCE_BUCKETS:
        for entry in getattr(resource_info, bucket_name, []):
            parent_dir = entry[0]
            if not parent_dir:
                continue
            top = parent_dir.split("/", 1)[0]
            if not top.endswith(".bundle"):
                continue
            if parent_dir not in (top, top + "/Contents"):
                continue

            # lint-allow: depset-flatten terminal: bounded by the app's plugin resource bundles
            for f in entry[2].to_list():
                if f.basename != "Info.plist":
                    continue
                key = top.lower()
                prev = seen.get(key)
                if prev != None and (prev.owner != f.owner or prev.path != f.path):
                    fail("{label}: duplicate resource bundle `{bundle}` produced by both {a} and {b}.".format(
                        label = label,
                        bundle = top,
                        a = prev.owner,
                        b = f.owner,
                    ))
                seen[key] = f

def _collect_apple_plugin_inputs(entries, target_platform):
    """Collects CcInfo/SwiftInfo/files/SDK-link inputs for one platform."""
    cc_infos = []
    swift_infos = []
    files = []
    sdk_frameworks = []
    sdk_dylibs = []
    resource_infos = []
    framework_import_infos = []
    for entry in entries:
        if entry.platform != target_platform:
            continue
        if entry.cc_info:
            cc_infos.append(entry.cc_info)
        if entry.swift_info:
            swift_infos.append(entry.swift_info)
        if hasattr(entry, "files") and entry.files:
            files.append(entry.files)
        if hasattr(entry, "sdk_frameworks") and entry.sdk_frameworks:
            _append_unique(sdk_frameworks, entry.sdk_frameworks)
        if hasattr(entry, "sdk_dylibs") and entry.sdk_dylibs:
            _append_unique(sdk_dylibs, entry.sdk_dylibs)
        if getattr(entry, "resource_info", None) != None:
            resource_infos.append(entry.resource_info)
        if getattr(entry, "framework_import_info", None) != None:
            framework_import_infos.append(entry.framework_import_info)
    return struct(
        resource_infos = resource_infos,
        framework_import_infos = framework_import_infos,
        cc_infos = cc_infos,
        swift_infos = swift_infos,
        files = files,
        sdk_frameworks = sdk_frameworks,
        sdk_dylibs = sdk_dylibs,
    )

def _runner_provided_entries(entries, target_platform, provided, label):
    """The entries left once the plugins the runner provides are taken out.

    A name that is no Apple plugin library of the application on this
    platform fails, listing the valid names: a typo would otherwise build and
    link the library it meant to leave out.
    """
    if not provided:
        return entries
    known = {}
    for entry in entries:
        if entry.platform == target_platform and getattr(entry, "package", None):
            known[entry.package] = True
    unknown = [name for name in provided if name not in known]
    if unknown:
        fail(("%s: runner_provided_plugins names %s, which %s no %s plugin library of the application; " +
              "the packages with one are: %s") % (
            label,
            ", ".join(unknown),
            "is" if len(unknown) == 1 else "are",
            target_platform,
            ", ".join(sorted(known.keys())) or "(none)",
        ))
    left_out = {name: True for name in provided}
    return [entry for entry in entries if getattr(entry, "package", None) not in left_out]

def ios_no_swiftpm_model_notice(notices):
    """The one warning an iOS build prints when a `Package.swift` plugin's hub has no `swiftpm_model`.

    Deduplicates across every plugin in the app so the build prints one message
    instead of one per plugin or per target.

    Args:
        notices: List of `FlutterIosSwiftpmNoticeInfo` values from the app's iOS plugins.

    Returns:
        The formatted message string, or None when `notices` is empty.
    """
    if not notices:
        return None
    by_hub = {}
    for n in notices:
        by_hub.setdefault(n.hub_name, {})[n.plugin] = True
    hubs = sorted(by_hub.keys())
    plugins = sorted({p: True for hub in hubs for p in by_hub[hub]}.keys())
    hub_text = (
        "flutter.pub hub %r" % hubs[0] if len(hubs) == 1 else "flutter.pub hubs %s" % ", ".join([repr(h) for h in hubs])
    )
    return (
        "WARNING: iOS plugins with Package.swift (%s) from %s are building without `swiftpm_model` " +
        "(using the deprecated Starlark reader). Pin the app's Swift packages with `flutter_swiftpm_pin` " +
        "(`bazel run //:swiftpm_pin`) and set `flutter.pub(swiftpm_model = \"//:swiftpm_model.json\")`."
    ) % (", ".join(plugins), hub_text)

def _excluded_entries(entries, excluded):
    """The entries left once plugins in `exclude_plugins` are taken out.

    Unlike `runner_provided_plugins`, an excluded plugin with registration
    metadata but no Apple plugin library in `entries` is no error (the
    registrant validates `exclude_plugins` against the app's native iOS
    plugins, and pinned-model apps carry no libraries here).
    """
    if not excluded:
        return entries
    left_out = {name: True for name in excluded}
    return [entry for entry in entries if getattr(entry, "package", None) not in left_out]

def _flutter_apple_plugins_aggregator_impl(ctx):
    flutter_info = ctx.attr.application[FlutterApplicationInfo]
    target_platform = ctx.attr.platform

    # lint-allow: depset-flatten terminal: the application's Apple plugin libraries, bounded by its plugins
    entries = flutter_info.apple_plugin_libraries.to_list()
    entries = _runner_provided_entries(entries, target_platform, ctx.attr.runner_provided_plugins, ctx.label)
    entries = _excluded_entries(entries, ctx.attr.exclude_plugins)
    refused = apple_plugins_refused_error(entries, target_platform)
    if refused:
        fail(refused)
    if target_platform == "ios":
        notices = [entry.swiftpm_notice for entry in entries if getattr(entry, "swiftpm_notice", None) != None]
        notice = ios_no_swiftpm_model_notice(notices)
        if notice:
            # buildifier: disable=print
            print(notice)
    else:
        error = macos_missing_pods_error([
            entry.missing_pods
            for entry in entries
            if entry.platform == target_platform and getattr(entry, "missing_pods", None) != None
        ])
        if error:
            fail(error)
    collected = _collect_apple_plugin_inputs(entries, target_platform)

    # The resource bundles of the plugin libraries (a SwiftPM model target's `<Package>_<Target>.bundle`):
    # the app bundles what `AppleResourceInfo` of its deps carries, and a library reached only through
    # this target's `application` attribute is not one of its deps.
    merged_resources = resources.merge_providers(providers = collected.resource_infos) if collected.resource_infos else None
    if merged_resources != None:
        _check_duplicate_resource_bundles(merged_resources, ctx.label)
    resource_providers = [merged_resources] if merged_resources != None else []
    framework_providers = [apple_provider.merge_apple_framework_import_info(collected.framework_import_infos)] if collected.framework_import_infos else []
    return resource_providers + framework_providers + [
        DefaultInfo(files = depset(transitive = collected.files)),
        cc_common.merge_cc_infos(cc_infos = collected.cc_infos),
        SwiftInfo(swift_infos = collected.swift_infos),
        FlutterApplePluginInfo(
            module_name = "",
            platform = target_platform,
            swift_srcs = depset(),
            objc_srcs = depset(),
            headers = depset(),
            modulemap = None,
            sdk_frameworks = tuple(collected.sdk_frameworks),
            sdk_dylibs = tuple(collected.sdk_dylibs),
        ),
    ]

# rule_test_coverage: no-actions
flutter_apple_plugins_aggregator = rule(
    implementation = _flutter_apple_plugins_aggregator_impl,
    attrs = {
        "application": attr.label(
            doc = "A flutter_application target whose transitive deps carry " +
                  "Apple plugin libraries via FlutterApplicationInfo.apple_plugin_libraries.",
            mandatory = True,
            providers = [FlutterApplicationInfo],
        ),
        "exclude_plugins": attr.string_list(
            doc = "Pub package names of plugins excluded from the app: their Apple plugin " +
                  "libraries are left out, so nothing builds or links them. A name with no " +
                  "Apple plugin library in the application is no error.",
        ),
        "platform": attr.string(
            doc = "Target platform: 'macos' or 'ios'.",
            mandatory = True,
            values = ["macos", "ios"],
        ),
        "runner_provided_plugins": attr.string_list(
            doc = "Pub package names of plugins whose native code the runner provides itself " +
                  "(from its own CocoaPods, for example): their Apple plugin libraries are left " +
                  "out, so nothing builds or links them. The registrant still registers them. " +
                  "A name that is no Apple plugin library of the application is an error.",
        ),
        "_macos_one_cpu": MACOS_ONE_CPU_ATTR,
    },
    doc = "Merges transitive Apple plugin libraries from a flutter_application " +
          "into a single CcInfo + SwiftInfo target the runner can depend on.",
)

# -- Mixed Swift + Objective-C plugins -----------------------------------------
#
# A mixed plugin has two halves that cannot be each other's dep: the ObjC half
# compiles against the Swift half's generated header, so the Swift half cannot
# also depend on the ObjC implementation. The public target is therefore a
# merge of both, carrying the same providers a single-layer plugin does. A
# pure-ObjC plugin, and a Swift plugin with a local C-family target, are the
# same merge, so that building the public target compiles their ObjC (#928).

def _own_link_archives(label, cc_info):
    """The static libraries of `cc_info`'s link that targets of `label`'s package own.

    An app that links the plugin links these archives, so building the public target builds them
    too: the plugin's Objective-C (its `_<name>__objc` library, its local C-family targets) then
    compiles on `bazel build` of the plugin and not only on an app's link (#928). Archives of other
    packages (the Flutter engine, other plugins, SwiftPM packages) are left to their own targets.
    """
    archives = []

    # lint-allow: depset-flatten one Apple plugin library's native link inputs, for the archives of its own package; not a Dart closure
    for linker_input in cc_info.linking_context.linker_inputs.to_list():
        owner = linker_input.owner
        if owner.repo_name != label.repo_name or owner.package != label.package:
            continue
        for library in linker_input.libraries:
            archive = library.static_library or library.pic_static_library
            if archive:
                archives.append(archive)
    return archives

def _flutter_apple_plugin_bundle_impl(ctx):
    """Merge the Swift and ObjC halves into the public plugin target."""
    cc_infos = []
    objc_infos = []
    swift_infos = []
    dep_files = []
    fw_infos = []
    for dep in ctx.attr.deps + ctx.attr.clang_module_deps:
        if CcInfo in dep:
            cc_infos.append(dep[CcInfo])
        if ObjcInfo in dep:
            objc_infos.append(dep[ObjcInfo])
        if SwiftInfo in dep:
            swift_infos.append(dep[SwiftInfo])
        dep_files.append(dep[DefaultInfo].files)
    for dep in ctx.attr.clang_module_deps:
        if AppleFrameworkImportInfo in dep:
            fw_infos.append(dep[AppleFrameworkImportInfo])

    cc_info = cc_common.merge_cc_infos(cc_infos = cc_infos)
    fw_providers = [apple_provider.merge_apple_framework_import_info(fw_infos)] if fw_infos else []
    return fw_providers + [
        DefaultInfo(files = depset(_own_link_archives(ctx.label, cc_info), transitive = dep_files)),
        cc_info,
        new_objc_provider(providers = objc_infos),
        SwiftInfo(direct_swift_infos = swift_infos),
        FlutterApplePluginInfo(
            module_name = ctx.attr.module_name,
            platform = ctx.attr.platform,
            swift_srcs = depset(ctx.files.swift_srcs),
            objc_srcs = depset(ctx.files.objc_srcs),
            headers = depset(ctx.files.headers),
            modulemap = None,
            sdk_frameworks = tuple(ctx.attr.sdk_frameworks),
            sdk_dylibs = tuple(ctx.attr.sdk_dylibs),
        ),
    ]

flutter_apple_plugin_bundle = rule(
    implementation = _flutter_apple_plugin_bundle_impl,
    attrs = {
        "clang_module_deps": attr.label_list(
            aspects = [swift_clang_module_aspect, framework_provider_aspect],
            default = [],
            doc = "C-family dependencies whose Clang module SwiftInfo must be synthesized.",
        ),
        "deps": attr.label_list(
            default = [],
            doc = "The Swift library and the ObjC implementation library to merge.",
        ),
        "headers": attr.label_list(
            allow_files = True,
            default = [],
            doc = "Plugin header files reported to FlutterApplePluginInfo.",
        ),
        "module_name": attr.string(
            default = "",
            doc = "Swift/Clang module name reported to FlutterApplePluginInfo.",
        ),
        "objc_srcs": attr.label_list(
            allow_files = True,
            default = [],
            doc = "Objective-C/C++ source files reported to FlutterApplePluginInfo.",
        ),
        "platform": attr.string(
            default = "macos",
            doc = "Target Apple platform ('ios' or 'macos').",
            values = ["macos", "ios"],
        ),
        "sdk_dylibs": attr.string_list(
            default = [],
            doc = "Apple SDK dynamic libraries reported to FlutterApplePluginInfo.",
        ),
        "sdk_frameworks": attr.string_list(
            default = [],
            doc = "Apple SDK frameworks reported to FlutterApplePluginInfo.",
        ),
        "swift_srcs": attr.label_list(
            allow_files = True,
            default = [],
            doc = "Swift source files reported to FlutterApplePluginInfo.",
        ),
    },
    provides = [
        DefaultInfo,
        CcInfo,
        ObjcInfo,
        SwiftInfo,
        FlutterApplePluginInfo,
    ],
    doc = "Merges the Swift and ObjC halves of an Apple plugin " +
          "into the public target's DefaultInfo, CcInfo, ObjcInfo, SwiftInfo and " +
          "FlutterApplePluginInfo. Its default outputs also hold the static libraries of its link " +
          "that targets of its own package own, so `bazel build` of the plugin compiles all of its " +
          "native sources, as an app's link does.",
)
