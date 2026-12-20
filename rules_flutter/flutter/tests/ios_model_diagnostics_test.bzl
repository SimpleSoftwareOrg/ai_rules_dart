"""Unit and analysis tests for iOS model diagnostics (#1147 and #940)."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("@rules_apple//apple:providers.bzl", "AppleFrameworkImportInfo")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load("//flutter:defs.bzl", "flutter_plugin")
load("//flutter:ios.bzl", "flutter_apple_plugin_library")
load("//flutter:macos.bzl", "flutter_apple_xcframework_import")
load("//flutter:providers.bzl", "FlutterApplicationInfo", "FlutterInfo")
load("//flutter/private:flutter_apple_plugin_library.bzl", "flutter_apple_plugin_objc_library")
load("//flutter/private:flutter_apple_plugins_aggregator.bzl", "flutter_apple_plugins_aggregator", "ios_no_swiftpm_model_notice")
load("//flutter/private:flutter_ios_swiftpm_notice.bzl", "flutter_ios_swiftpm_notice")
load("//flutter/private:flutter_pub_apple.bzl", "apple_plugin_targets", "plugin_apple_libs_arg", "plugin_privacy_files_arg")
load("//flutter/private:flutter_pub_apple_local.bzl", "apply_apple_native_deps")
load("//flutter/private:swiftpm_resolved.bzl", "pub_spoke_swiftpm_attrs")
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

_MINIMAL_MANIFEST = """// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "plain_spm",
    platforms: [.iOS("12.0")],
    products: [.library(name: "plain_spm", targets: ["plain_spm"])],
    targets: [.target(name: "plain_spm")]
)
"""

_BIGINT_MANIFEST = """// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "spm_bigint_plugin",
    platforms: [.iOS("12.0")],
    products: [.library(name: "spm_bigint_plugin", targets: ["spm_bigint_plugin"])],
    dependencies: [
        .package(url: "https://github.com/attaswift/BigInt.git", exact: "6.0.1"),
    ],
    targets: [
        .target(
            name: "spm_bigint_plugin",
            dependencies: [.product(name: "BigInt", package: "BigInt")]
        ),
    ]
)
"""

_UNREADABLE_MANIFEST = """// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "bad_spm",
    dependencies: [.package(
"""

_PODS_ONLY_PODSPEC = """\
Pod::Spec.new do |s|
  s.name = 'google_maps_flutter_ios'
  s.dependency 'Flutter'
  s.dependency 'GoogleMaps', '>= 8.4', '< 11.0'
  s.dependency 'Google-Maps-iOS-Utils', '>= 5.0', '< 7.0'
end
"""

_FLUTTER_ONLY_PODSPEC = """\
Pod::Spec.new do |s|
  s.name = 'plain_objc'
  s.dependency 'Flutter'
end
"""

def _fake_spoke(
        files,
        dirs = None,
        has_swiftpm_model = False,
        ios_native_deps = None,
        plugin_native_deps = None,
        hub_name = "deps",
        written = None,
        swiftpm_own_macos = ""):
    """Build a fake spoke repository context for `apply_apple_native_deps`."""
    dirs_map = dirs if dirs != None else {}

    def _path(rel):
        p = str(rel)
        is_dir = p in dirs_map
        base = p.rpartition("/")[2] if "/" in p else p
        return struct(
            exists = (p in files) or is_dir,
            is_dir = is_dir,
            basename = base,
            readdir = lambda: [
                struct(basename = name, is_dir = is_d)
                for name, is_d in dirs_map.get(p, [])
            ],
        )

    def _file(rel, content):
        if written != None:
            written[rel] = content

    return struct(
        attr = struct(
            has_swiftpm_model = has_swiftpm_model,
            hub_name = hub_name,
            ios_native_deps = ios_native_deps,
            lock_packages = [],
            package_resolved = None,
            package_sha256 = None,
            plugin_defines = [],
            plugin_native_deps = plugin_native_deps,
            pubspec_lock = None,
            scc_targets = {},
            swiftpm_own_macos = swiftpm_own_macos,
        ),
        path = _path,
        read = lambda rel: files[str(rel)],
        file = _file,
    )

def _spoke_plugin_content(plugin, srcs, target_name = None):
    """Render a minimal spoke BUILD containing both `flutter_plugin` and Apple library targets."""
    rule_name = target_name or plugin
    return (
        'flutter_plugin(\n    name = "{rule_name}",\n'.format(rule_name = rule_name) +
        plugin_apple_libs_arg(plugin, [], srcs) +
        plugin_privacy_files_arg([], ["ios/Resources/PrivacyInfo.xcprivacy"]) +
        '    visibility = ["//visibility:public"],\n)\n' +
        apple_plugin_targets(plugin, srcs, [], "ios")
    )

def _notice_formatting_test_impl(ctx):
    """#1147: `ios_no_swiftpm_model_notice` deduplicates, sorts, and names the pin command."""
    env = unittest.begin(ctx)
    asserts.equals(env, None, ios_no_swiftpm_model_notice([]))

    single = ios_no_swiftpm_model_notice([struct(hub_name = "deps", plugin = "url_launcher_ios")])
    asserts.true(env, single != None)
    for part in (
        "url_launcher_ios",
        'flutter.pub hub "deps"',
        "swiftpm_model",
        "flutter_swiftpm_pin",
        "bazel run //:swiftpm_pin",
        'flutter.pub(swiftpm_model = "//:swiftpm_model.json")',
    ):
        asserts.true(env, part in single, "%r missing from %r" % (part, single))

    multi = ios_no_swiftpm_model_notice([
        struct(hub_name = "zeta_hub", plugin = "url_launcher_ios"),
        struct(hub_name = "alpha_hub", plugin = "firebase_core"),
        struct(hub_name = "alpha_hub", plugin = "firebase_core"),
        struct(hub_name = "zeta_hub", plugin = "image_picker_ios"),
    ])
    asserts.true(env, "firebase_core, image_picker_ios, url_launcher_ios" in multi, multi)
    asserts.true(env, 'flutter.pub hubs "alpha_hub", "zeta_hub"' in multi, multi)
    return unittest.end(env)

_notice_formatting_test = unittest.make(_notice_formatting_test_impl)

def _spoke_emits_notice_without_model_test_impl(ctx):
    """#1147: a `Package.swift` spoke emits `flutter_ios_swiftpm_notice` iff `swiftpm_model` is absent."""
    env = unittest.begin(ctx)
    srcs = ["ios/plain_spm/Sources/plain_spm"]
    files = {
        "ios/plain_spm/Package.swift": _MINIMAL_MANIFEST,
    }
    apple = struct(macos_srcs = [], ios_srcs = srcs, macos_podspec = None, ios_podspec = None)

    for target_name in (None, "_flutter_info"):
        base = _spoke_plugin_content("plain_spm", srcs, target_name = target_name)
        without_model = apply_apple_native_deps(_fake_spoke(files, has_swiftpm_model = False), "plain_spm", apple, base)
        asserts.true(env, "flutter_ios_swiftpm_notice(" in without_model, without_model)
        asserts.true(env, '":_plain_spm__ios_swiftpm_notice"' in without_model, without_model)
        asserts.true(env, '"@rules_flutter//flutter/private/settings:plugins_from_model_on": [],' in without_model, without_model)
        asserts.false(env, "plugins_from_model_ios_on" in without_model, without_model)

        with_model = apply_apple_native_deps(_fake_spoke(files, has_swiftpm_model = True), "plain_spm", apple, base)
        asserts.false(env, "flutter_ios_swiftpm_notice" in with_model, with_model)

        # Local-only Package.swift plugins (0 external packages) must still keep their
        # spoke library & privacy manifest under plugins_from_model in mixed-mode apps
        # while retaining plugins_from_model_on: [] for non-iOS branches.
        asserts.true(env, '"@rules_flutter//flutter/private/settings:plugins_from_model_ios_on": [' in with_model, with_model)
        asserts.true(env, '"@rules_flutter//flutter/private/settings:plugins_from_model_on": [],' in with_model, with_model)

        darwin_manifest = {"darwin/plain_spm/Package.swift": _MINIMAL_MANIFEST}
        with_darwin_model = apply_apple_native_deps(
            _fake_spoke(darwin_manifest, has_swiftpm_model = True),
            "plain_spm",
            struct(macos_srcs = [], ios_srcs = ["darwin/plain_spm/Sources/plain_spm"], macos_podspec = None, ios_podspec = None),
            _spoke_plugin_content("plain_spm", ["darwin/plain_spm/Sources/plain_spm"], target_name = target_name),
        )
        asserts.true(env, '"@rules_flutter//flutter/private/settings:plugins_from_model_ios_on": [' in with_darwin_model, with_darwin_model)
        asserts.true(env, '"@rules_flutter//flutter/private/settings:plugins_from_model_on": [],' in with_darwin_model, with_darwin_model)

        with_refused_manifest = apply_apple_native_deps(
            _fake_spoke({"ios/plain_spm/Package.swift": _UNREADABLE_MANIFEST}, has_swiftpm_model = True),
            "plain_spm",
            apple,
            base,
        )
        asserts.false(env, "plugins_from_model_ios_on" in with_refused_manifest, with_refused_manifest)
        asserts.true(env, '"@rules_flutter//flutter/private/settings:plugins_from_model_on": [],' in with_refused_manifest, with_refused_manifest)

        with_native_deps = apply_apple_native_deps(
            _fake_spoke(files, has_swiftpm_model = False, plugin_native_deps = ["@//:custom_dep"]),
            "plain_spm",
            apple,
            base,
        )
        asserts.false(env, "flutter_ios_swiftpm_notice" in with_native_deps, with_native_deps)

    # No Package.swift: no SwiftPM notice.
    pods_only = apply_apple_native_deps(
        _fake_spoke({}, has_swiftpm_model = False),
        "plain_spm",
        struct(macos_srcs = [], ios_srcs = ["ios/Classes"], macos_podspec = None, ios_podspec = None),
        _spoke_plugin_content("plain_spm", ["ios/Classes"]),
    )
    asserts.false(env, "flutter_ios_swiftpm_notice" in pods_only, pods_only)
    pods_only_with_model = apply_apple_native_deps(
        _fake_spoke({}, has_swiftpm_model = True),
        "plain_spm",
        struct(macos_srcs = [], ios_srcs = ["ios/Classes"], macos_podspec = None, ios_podspec = None),
        _spoke_plugin_content("plain_spm", ["ios/Classes"]),
    )
    asserts.false(env, "plugins_from_model_ios_on" in pods_only_with_model, pods_only_with_model)
    asserts.true(env, '"@rules_flutter//flutter/private/settings:plugins_from_model_on": [],' in pods_only_with_model, pods_only_with_model)

    # A macOS plugin whose `own` Package.swift target declares resources is supported on macOS (#566).
    mac_own_spec = json.encode({
        "own": {
            "name": "mac_own",
            "products": {},
            "targets": {
                "mac_own": {"resources": [{"path": "Resources/PrivacyInfo.xcprivacy", "rule": "process"}]},
            },
            "traits": [],
        },
        "root": "macos/mac_own",
    })
    mac_own_content = apple_plugin_targets("mac_own", [], ["macos/Classes"], "macos")
    mac_own_allowed = apply_apple_native_deps(
        _fake_spoke({}, swiftpm_own_macos = mac_own_spec),
        "mac_own",
        struct(macos_srcs = ["macos/Classes"], ios_srcs = [], macos_podspec = None, ios_podspec = None),
        mac_own_content,
    )
    asserts.false(env, "mac_own_apple_macos_unbuildable" in mac_own_allowed, mac_own_allowed)
    asserts.false(env, "not supported on macOS yet (see #566)" in mac_own_allowed, mac_own_allowed)

    # Refused Package.swift: fails analysis via unbuildable, no extra notice.
    refused = apply_apple_native_deps(
        _fake_spoke({"ios/bad_spm/Package.swift": _UNREADABLE_MANIFEST}, has_swiftpm_model = False),
        "bad_spm",
        struct(macos_srcs = [], ios_srcs = ["ios/bad_spm/Sources/bad_spm"], macos_podspec = None, ios_podspec = None),
        _spoke_plugin_content("bad_spm", ["ios/bad_spm/Sources/bad_spm"]),
    )
    asserts.false(env, "flutter_ios_swiftpm_notice" in refused, refused)
    asserts.true(env, "bad_spm_apple_ios_unbuildable" in refused, refused)

    # Existing ios_libs on flutter_plugin(...) is preserved (no duplicate ios_libs kwarg).
    base_with_ios_libs = (
        'flutter_plugin(\n    name = "plain_spm",\n' +
        '    ios_libs = [":existing_ios_lib"],\n' +
        plugin_apple_libs_arg("plain_spm", [], srcs) +
        '    visibility = ["//visibility:public"],\n)\n' +
        apple_plugin_targets("plain_spm", srcs, [], "ios")
    )
    guarded = apply_apple_native_deps(_fake_spoke(files, has_swiftpm_model = False), "plain_spm", apple, base_with_ios_libs)
    asserts.equals(env, 1, guarded.count("ios_libs ="), guarded)
    asserts.false(env, "flutter_ios_swiftpm_notice" in guarded, guarded)

    return unittest.end(env)

_spoke_emits_notice_without_model_test = unittest.make(_spoke_emits_notice_without_model_test_impl)

def _standalone_swiftpm_model_no_duplicate_ios_libs_test_impl(ctx):
    """Standalone `flutter.swiftpm_model` / `@swift_*` deps skip notice and never duplicate `ios_libs`."""
    env = unittest.begin(ctx)
    srcs = ["ios/spm_bigint_plugin/Sources/spm_bigint_plugin"]
    model_label = "@swift_bigint_" + "0" * 64 + "//:BigInt"
    files = {
        "ios/spm_bigint_plugin/Package.swift": _BIGINT_MANIFEST,
        "//:ios_native_deps.json": json.encode({
            "version": 1,
            "swift_package_product_deps": {"bigint:BigInt": model_label},
        }),
    }
    apple = struct(macos_srcs = [], ios_srcs = srcs, macos_podspec = None, ios_podspec = None)
    base = _spoke_plugin_content("spm_bigint_plugin", srcs)

    # Even with has_swiftpm_model=False, `@swift_*` model labels in ios deps suppress the notice
    # so `ios_libs = select(...)` is emitted once for apple_resources and never duplicated.
    out = apply_apple_native_deps(
        _fake_spoke(files, has_swiftpm_model = False, ios_native_deps = "//:ios_native_deps.json"),
        "spm_bigint_plugin",
        apple,
        base,
    )
    asserts.equals(env, 1, out.count("    ios_libs = select({"), out)
    asserts.true(env, ":_spm_bigint_plugin_apple_ios__apple_resources" in out, out)
    asserts.false(env, "flutter_ios_swiftpm_notice" in out, out)

    # `pub_spoke_swiftpm_attrs` propagates standalone `flutter.swiftpm_model` to `has_swiftpm_model`.
    pub_tag = struct(lock = "//:pubspec.lock", name = "deps", swift_package_resolved = None)
    without_standalone = pub_spoke_swiftpm_attrs(pub_tag, include_ios_native_deps = True)
    with_standalone = pub_spoke_swiftpm_attrs(
        pub_tag,
        include_ios_native_deps = True,
        has_standalone_swiftpm_model = True,
    )
    asserts.false(env, without_standalone.has_swiftpm_model)
    asserts.true(env, with_standalone.has_swiftpm_model)
    return unittest.end(env)

_standalone_swiftpm_model_no_duplicate_ios_libs_test = unittest.make(
    _standalone_swiftpm_model_no_duplicate_ios_libs_test_impl,
)

def _pods_only_swiftpm_spoke_test_impl(ctx):
    """#940: `swiftpm_model` refuses a pods-only plugin only when its podspec has external pod deps."""
    env = unittest.begin(ctx)
    srcs = ["ios/Classes"]
    apple = struct(macos_srcs = [], ios_srcs = srcs)
    base = _spoke_plugin_content("google_maps_flutter_ios", srcs)

    # 1. Pods-only plugin with external s.dependency under swiftpm_model -> unbuildable on iOS,
    # keeping plugins_from_model_on: [] so hybrid apple_model builds still bypass it.
    written = {}
    refused = apply_apple_native_deps(
        _fake_spoke(
            {"ios/google_maps_flutter_ios.podspec": _PODS_ONLY_PODSPEC},
            has_swiftpm_model = True,
            written = written,
        ),
        "google_maps_flutter_ios",
        apple,
        base,
    )
    asserts.equals(env, ["apple_unbuildable.bzl"], written.keys())
    asserts.true(env, 'name = "google_maps_flutter_ios_apple_ios_unbuildable"' in refused, refused)
    for part in (
        "google_maps_flutter_ios",
        "Package.swift",
        "GoogleMaps, Google-Maps-iOS-Utils",
        "apple_model.pin(swiftpm_model = ...)",
        "bazel run //:apple_pin",
        "@apple_model//:defs.bzl",
        "apple_plugin_deps",
        '"@rules_flutter//flutter/private/settings:plugins_from_model_on": [],',
    ):
        asserts.true(env, part in refused, "%r missing from:\n%s" % (part, refused))

    # 2. Pods-only plugin with only `s.dependency 'Flutter'` -> still builds cleanly.
    plain_written = {}
    plain = apply_apple_native_deps(
        _fake_spoke(
            {"ios/plain_objc.podspec": _FLUTTER_ONLY_PODSPEC},
            has_swiftpm_model = True,
            written = plain_written,
        ),
        "plain_objc",
        struct(macos_srcs = [], ios_srcs = ["ios/Classes"]),
        _spoke_plugin_content("plain_objc", ["ios/Classes"]),
    )
    asserts.equals(env, {}, plain_written)
    asserts.false(env, "unbuildable" in plain, plain)

    # 3. Plugin with BOTH Package.swift AND podspec with s.dependency -> uses Package.swift, not refused.
    both_written = {}
    both = apply_apple_native_deps(
        _fake_spoke(
            {
                "ios/google_maps_flutter_ios.podspec": _PODS_ONLY_PODSPEC,
                "ios/google_maps_flutter_ios/Package.swift": _MINIMAL_MANIFEST.replace("plain_spm", "google_maps_flutter_ios"),
            },
            has_swiftpm_model = True,
            written = both_written,
        ),
        "google_maps_flutter_ios",
        struct(macos_srcs = [], ios_srcs = ["ios/google_maps_flutter_ios/Sources/google_maps_flutter_ios"]),
        _spoke_plugin_content("google_maps_flutter_ios", ["ios/google_maps_flutter_ios/Sources/google_maps_flutter_ios"]),
    )
    asserts.equals(env, {}, both_written)
    asserts.false(env, "unbuildable" in both, both)

    # 4. Pods-only plugin with apple_plugin_deps override -> not refused.
    mapped_written = {}
    mapped = apply_apple_native_deps(
        _fake_spoke(
            {"ios/google_maps_flutter_ios.podspec": _PODS_ONLY_PODSPEC},
            has_swiftpm_model = True,
            plugin_native_deps = "//:maps_pods",
            written = mapped_written,
        ),
        "google_maps_flutter_ios",
        apple,
        base,
    )
    asserts.equals(env, {}, mapped_written)
    asserts.false(env, "unbuildable" in mapped, mapped)

    # 5. Without swiftpm_model (e.g., apple_model-only hub) -> unchanged, not refused.
    no_model_written = {}
    no_model = apply_apple_native_deps(
        _fake_spoke(
            {"ios/google_maps_flutter_ios.podspec": _PODS_ONLY_PODSPEC},
            has_swiftpm_model = False,
            written = no_model_written,
        ),
        "google_maps_flutter_ios",
        apple,
        base,
    )
    asserts.equals(env, {}, no_model_written)
    asserts.false(env, "unbuildable" in no_model, no_model)
    return unittest.end(env)

_pods_only_swiftpm_spoke_test = unittest.make(_pods_only_swiftpm_spoke_test_impl)

# -- Analysis tests: configuration behavior across iOS, hybrid apple_model, and Linux --------

def _unbuildable_standin_impl(ctx):
    if ctx.configuration.is_tool_configuration():
        return [CcInfo()]
    fail(ctx.attr.message)

_unbuildable_standin = rule(
    implementation = _unbuildable_standin_impl,
    attrs = {"message": attr.string(mandatory = True)},
)

def _fake_app_impl(ctx):
    libs = []
    if ctx.attr.plugin != None:
        libs.append(ctx.attr.plugin[FlutterInfo].apple_plugin_libraries)
    for plugin in ctx.attr.plugins:
        libs.append(plugin[FlutterInfo].apple_plugin_libraries)
    return [
        FlutterApplicationInfo(
            aot_strip = False,
            apple_plugin_libraries = depset(transitive = libs),
        ),
    ]

_fake_app = rule(
    implementation = _fake_app_impl,
    attrs = {
        "plugin": attr.label(providers = [FlutterInfo]),
        "plugins": attr.label_list(default = [], providers = [FlutterInfo]),
    },
)

def _ios_failure_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "google_maps_flutter_ios")
    asserts.expect_failure(env, "GoogleMaps")
    asserts.expect_failure(env, "apple_model")
    return analysistest.end(env)

# Runs on `rules_apple` with a fake Xcode config on Linux;
# `_hybrid_model_passes_analysis_test` verifies `@platforms//os:ios` +
# `plugins_from_model_on` coexistence under `rules_apple`.
_ios_pods_only_fails_analysis_test = analysistest.make(
    _ios_failure_test_impl,
    expect_failure = True,
    config_settings = {
        "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:macos_arm64"))],
        "//command_line_option:platforms": str(Label("//flutter/platforms:ios_arm64")),
        "//command_line_option:xcode_version_config": str(Label("//flutter/tests:ios_test_fake_xcode_config")),
        str(Label("//flutter:profile")): False,
        str(Label("//flutter/private/settings:plugins_from_model")): False,
    },
)

def _passes_without_error_impl(ctx):
    env = analysistest.begin(ctx)
    return analysistest.end(env)

_hybrid_model_passes_analysis_test = analysistest.make(
    _passes_without_error_impl,
    config_settings = {
        "//command_line_option:platforms": str(Label("//flutter/platforms:ios_arm64")),
        str(Label("//flutter/private/settings:plugins_from_model")): True,
    },
)

_linux_passes_analysis_test = analysistest.make(
    _passes_without_error_impl,
    config_settings = {
        "//command_line_option:platforms": str(Label("//flutter/platforms:linux_x64")),
        str(Label("//flutter/private/settings:plugins_from_model")): False,
    },
)

def _notice_present_on_ios_test_impl(ctx):
    env = analysistest.begin(ctx)
    info = analysistest.target_under_test(env)[FlutterInfo]
    notices = [
        entry.swiftpm_notice
        for entry in info.apple_plugin_libraries.to_list()
        if getattr(entry, "swiftpm_notice", None) != None
    ]
    asserts.equals(env, 1, len(notices), notices)
    asserts.equals(env, "deps", notices[0].hub_name)
    asserts.equals(env, "plain_spm", notices[0].plugin)
    return analysistest.end(env)

_notice_present_on_ios_test = analysistest.make(
    _notice_present_on_ios_test_impl,
    config_settings = {
        "//command_line_option:platforms": str(Label("//flutter/platforms:ios_arm64")),
        str(Label("//flutter/private/settings:plugins_from_model")): False,
    },
)

def _notice_absent_test_impl(ctx):
    env = analysistest.begin(ctx)
    info = analysistest.target_under_test(env)[FlutterInfo]
    notices = [
        entry.swiftpm_notice
        for entry in info.apple_plugin_libraries.to_list()
        if getattr(entry, "swiftpm_notice", None) != None
    ]
    asserts.equals(env, [], notices)
    return analysistest.end(env)

_notice_absent_on_linux_test = analysistest.make(
    _notice_absent_test_impl,
    config_settings = {
        "//command_line_option:platforms": str(Label("//flutter/platforms:linux_x64")),
        str(Label("//flutter/private/settings:plugins_from_model")): False,
    },
)

_notice_absent_on_apple_model_test = analysistest.make(
    _notice_absent_test_impl,
    config_settings = {
        "//command_line_option:platforms": str(Label("//flutter/platforms:ios_arm64")),
        str(Label("//flutter/private/settings:plugins_from_model")): True,
    },
)

_aggregator_on_ios_analyzes_test = analysistest.make(
    _passes_without_error_impl,
    config_settings = {
        "//command_line_option:platforms": str(Label("//flutter/platforms:ios_arm64")),
        str(Label("//flutter/private/settings:plugins_from_model")): False,
    },
)

def _assert_no_engine_framework_import(env, tut, label_desc, expect_tinykit = True):
    asserts.true(
        env,
        AppleFrameworkImportInfo in tut,
        "Expected AppleFrameworkImportInfo on %s (%s)" % (label_desc, tut.label),
    )
    fw_paths = [f.short_path for f in tut[AppleFrameworkImportInfo].framework_imports.to_list()]
    if expect_tinykit:
        asserts.true(
            env,
            any(["TinyKit.framework" in p for p in fw_paths]),
            "Expected TinyKit.framework in AppleFrameworkImportInfo.framework_imports on %s, got %s" % (label_desc, fw_paths),
        )
    leaked = [p for p in fw_paths if "FlutterMacOS.framework" in p or "Flutter.framework" in p]
    asserts.equals(
        env,
        [],
        leaked,
        "Engine framework leaked into AppleFrameworkImportInfo.framework_imports on %s: %s" % (label_desc, fw_paths),
    )

def _macos_dynamic_framework_aggregator_test_impl(ctx):
    env = analysistest.begin(ctx)
    _assert_no_engine_framework_import(env, analysistest.target_under_test(env), "macOS target")
    return analysistest.end(env)

_macos_dynamic_framework_aggregator_test = analysistest.make(
    _macos_dynamic_framework_aggregator_test_impl,
    config_settings = {
        "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:macos_arm64"))],
        "//command_line_option:platforms": str(Label("//flutter/platforms:macos_arm64")),
        "//command_line_option:xcode_version_config": str(Label("//flutter/tests:ios_test_fake_xcode_config")),
        str(Label("//flutter/settings:apple_backend")): "rules_apple",
    },
)

def _ios_dynamic_framework_aggregator_test_impl(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    _assert_no_engine_framework_import(env, tut, "iOS target")
    fw_paths = [f.short_path for f in tut[AppleFrameworkImportInfo].framework_imports.to_list()]
    asserts.equals(env, len(fw_paths), len({p: True for p in fw_paths}), "Expected deduplicated framework imports, got %s" % fw_paths)
    return analysistest.end(env)

_ios_dynamic_framework_aggregator_test = analysistest.make(
    _ios_dynamic_framework_aggregator_test_impl,
    config_settings = {
        "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:macos_arm64"))],
        "//command_line_option:platforms": str(Label("//flutter/platforms:ios_arm64")),
        "//command_line_option:xcode_version_config": str(Label("//flutter/tests:ios_test_fake_xcode_config")),
        str(Label("//flutter/settings:apple_backend")): "rules_apple",
    },
)

def ios_model_diagnostics_test_suite(name):
    """Registers the #1147 and #940 unit and analysis tests.

    Args:
      name: Name prefix for the generated test targets and suite.
    """
    small_unittest_suite(
        name + "_unit",
        _notice_formatting_test,
        _spoke_emits_notice_without_model_test,
        _standalone_swiftpm_model_no_duplicate_ios_libs_test,
        _pods_only_swiftpm_spoke_test,
    )

    # #940 analysis fixtures: pods-only plugin with external pod dep under swiftpm_model.
    _unbuildable_standin(
        name = name + "_maps_unbuildable",
        message = (
            "Flutter plugin 'google_maps_flutter_ios': its ios side cannot be built: " +
            "it has no `Package.swift` and its podspec depends on pods GoogleMaps, Google-Maps-iOS-Utils: " +
            "pin its pods with `apple_model.pin(swiftpm_model = ...)` and `bazel run //:apple_pin`."
        ),
        tags = ["manual"],
    )
    flutter_apple_plugin_library(
        name = name + "_maps_apple_ios",
        srcs = [],
        module_name = "google_maps_flutter_ios",
        platform = "ios",
        tags = ["manual"],
        deps = [":" + name + "_maps_unbuildable"],
    )
    flutter_plugin(
        name = name + "_maps_plugin",
        apple_libs = select({
            "@platforms//os:ios": [":" + name + "_maps_apple_ios"],
            "//flutter/private/settings:plugins_from_model_on": [],
            "//conditions:default": [],
        }),
        package_name = "google_maps_flutter_ios",
        platforms = ["ios", "linux"],
        tags = ["manual"],
    )
    _ios_pods_only_fails_analysis_test(
        name = name + "_pods_only_ios_fails_test",
        size = "small",
        target_under_test = ":" + name + "_maps_plugin",
    )
    _hybrid_model_passes_analysis_test(
        name = name + "_pods_only_hybrid_passes_test",
        size = "small",
        target_under_test = ":" + name + "_maps_plugin",
    )
    _linux_passes_analysis_test(
        name = name + "_pods_only_linux_passes_test",
        size = "small",
        target_under_test = ":" + name + "_maps_plugin",
    )

    # #1147 analysis fixtures: Package.swift plugin without swiftpm_model.
    flutter_ios_swiftpm_notice(
        name = name + "_plain_spm_notice",
        hub_name = "deps",
        plugin = "plain_spm",
        tags = ["manual"],
    )
    flutter_plugin(
        name = name + "_plain_spm_plugin",
        ios_libs = select({
            "@platforms//os:ios": [":" + name + "_plain_spm_notice"],
            "//flutter/private/settings:plugins_from_model_on": [],
            "//conditions:default": [],
        }),
        package_name = "plain_spm",
        platforms = ["ios", "linux"],
        tags = ["manual"],
    )
    _fake_app(
        name = name + "_plain_spm_app",
        plugin = ":" + name + "_plain_spm_plugin",
        tags = ["manual"],
    )
    flutter_apple_plugins_aggregator(
        name = name + "_plain_spm_aggregator",
        application = ":" + name + "_plain_spm_app",
        platform = "ios",
        tags = ["manual"],
    )
    _notice_present_on_ios_test(
        name = name + "_notice_present_on_ios_test",
        size = "small",
        target_under_test = ":" + name + "_plain_spm_plugin",
    )
    _notice_absent_on_linux_test(
        name = name + "_notice_absent_on_linux_test",
        size = "small",
        target_under_test = ":" + name + "_plain_spm_plugin",
    )
    _notice_absent_on_apple_model_test(
        name = name + "_notice_absent_on_apple_model_test",
        size = "small",
        target_under_test = ":" + name + "_plain_spm_plugin",
    )
    _aggregator_on_ios_analyzes_test(
        name = name + "_aggregator_on_ios_analyzes_test",
        size = "small",
        target_under_test = ":" + name + "_plain_spm_aggregator",
    )

    flutter_apple_xcframework_import(
        name = name + "_mac_tinykit_dyn",
        framework = "//flutter/tests:TinyKit.framework",
        linkage = "dynamic",
    )
    flutter_apple_plugin_library(
        name = name + "_mac_dyn_plugin_apple_macos",
        srcs = [],
        dep_modules = True,
        module_name = "mac_dyn_plugin",
        platform = "macos",
        tags = ["manual"],
        deps = [":" + name + "_mac_tinykit_dyn"],
    )
    flutter_plugin(
        name = name + "_mac_dyn_plugin",
        apple_libs = select({
            "@platforms//os:macos": [":" + name + "_mac_dyn_plugin_apple_macos"],
            "//conditions:default": [],
        }),
        macos_libs = select({
            "@platforms//os:macos": [":_" + name + "_mac_dyn_plugin_apple_macos__apple_resources"],
            "//conditions:default": [],
        }),
        package_name = "mac_dyn_plugin",
        platforms = ["macos"],
        tags = ["manual"],
    )
    _fake_app(
        name = name + "_mac_dyn_app",
        plugin = ":" + name + "_mac_dyn_plugin",
        tags = ["manual"],
    )
    flutter_apple_plugins_aggregator(
        name = name + "_mac_dyn_aggregator",
        application = ":" + name + "_mac_dyn_app",
        platform = "macos",
        tags = ["manual"],
    )
    _macos_dynamic_framework_aggregator_test(
        name = name + "_macos_dynamic_framework_aggregator_test",
        size = "small",
        target_under_test = ":" + name + "_mac_dyn_aggregator",
    )
    _macos_dynamic_framework_aggregator_test(
        name = name + "_macos_dynamic_framework_resources_test",
        size = "small",
        target_under_test = ":_" + name + "_mac_dyn_plugin_apple_macos__apple_resources",
    )

    flutter_apple_xcframework_import(
        name = name + "_ios_tinykit_dyn",
        framework = "//flutter/tests:TinyKit.xcframework",
        linkage = "dynamic",
    )
    flutter_apple_plugin_library(
        name = name + "_ios_dyn_plugin_apple_ios",
        srcs = [],
        dep_modules = True,
        module_name = "ios_dyn_plugin",
        platform = "ios",
        tags = ["manual"],
        deps = [":" + name + "_ios_tinykit_dyn"],
    )
    flutter_plugin(
        name = name + "_ios_dyn_plugin",
        apple_libs = select({
            "@platforms//os:ios": [":" + name + "_ios_dyn_plugin_apple_ios"],
            "//conditions:default": [],
        }),
        ios_libs = select({
            "@platforms//os:ios": [":_" + name + "_ios_dyn_plugin_apple_ios__apple_resources"],
            "//conditions:default": [],
        }),
        package_name = "ios_dyn_plugin",
        platforms = ["ios"],
        tags = ["manual"],
    )
    _fake_app(
        name = name + "_ios_dyn_app",
        plugin = ":" + name + "_ios_dyn_plugin",
        tags = ["manual"],
    )
    flutter_apple_plugins_aggregator(
        name = name + "_ios_dyn_aggregator",
        application = ":" + name + "_ios_dyn_app",
        platform = "ios",
        tags = ["manual"],
    )
    _ios_dynamic_framework_aggregator_test(
        name = name + "_ios_dynamic_framework_aggregator_test",
        size = "small",
        target_under_test = ":" + name + "_ios_dyn_aggregator",
    )
    _ios_dynamic_framework_aggregator_test(
        name = name + "_ios_dynamic_framework_resources_test",
        size = "small",
        target_under_test = ":_" + name + "_ios_dyn_plugin_apple_ios__apple_resources",
    )

    # Two plugins using the same dynamic binary target (one directly, one via a sibling ObjC target)
    # propagate AppleFrameworkImportInfo and deduplicate the framework files once on the aggregator.
    flutter_apple_plugin_objc_library(
        name = name + "_ios_dyn_sibling_objc",
        module_name = "ios_dyn_sibling_objc",
        platform = "ios",
        deps = [":" + name + "_ios_tinykit_dyn"],
    )
    flutter_apple_plugin_library(
        name = name + "_ios_dyn_plugin2_apple_ios",
        srcs = [],
        dep_modules = True,
        module_name = "ios_dyn_plugin2",
        platform = "ios",
        tags = ["manual"],
        deps = [":" + name + "_ios_dyn_sibling_objc"],
    )
    flutter_plugin(
        name = name + "_ios_dyn_plugin2",
        apple_libs = select({
            "@platforms//os:ios": [":" + name + "_ios_dyn_plugin2_apple_ios"],
            "//conditions:default": [],
        }),
        ios_libs = select({
            "@platforms//os:ios": [":_" + name + "_ios_dyn_plugin2_apple_ios__apple_resources"],
            "//conditions:default": [],
        }),
        package_name = "ios_dyn_plugin2",
        platforms = ["ios"],
        tags = ["manual"],
    )
    _ios_dynamic_framework_aggregator_test(
        name = name + "_ios_dyn_plugin2_resources_test",
        size = "small",
        target_under_test = ":_" + name + "_ios_dyn_plugin2_apple_ios__apple_resources",
    )
    _fake_app(
        name = name + "_ios_shared_dyn_app",
        plugins = [":" + name + "_ios_dyn_plugin", ":" + name + "_ios_dyn_plugin2"],
        tags = ["manual"],
    )
    flutter_apple_plugins_aggregator(
        name = name + "_ios_shared_dyn_aggregator",
        application = ":" + name + "_ios_shared_dyn_app",
        platform = "ios",
        tags = ["manual"],
    )
    _ios_dynamic_framework_aggregator_test(
        name = name + "_ios_shared_dyn_aggregator_test",
        size = "small",
        target_under_test = ":" + name + "_ios_shared_dyn_aggregator",
    )

    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_unit",
            ":" + name + "_pods_only_ios_fails_test",
            ":" + name + "_pods_only_hybrid_passes_test",
            ":" + name + "_pods_only_linux_passes_test",
            ":" + name + "_notice_present_on_ios_test",
            ":" + name + "_notice_absent_on_linux_test",
            ":" + name + "_notice_absent_on_apple_model_test",
            ":" + name + "_aggregator_on_ios_analyzes_test",
            ":" + name + "_macos_dynamic_framework_aggregator_test",
            ":" + name + "_macos_dynamic_framework_resources_test",
            ":" + name + "_ios_dynamic_framework_aggregator_test",
            ":" + name + "_ios_dynamic_framework_resources_test",
            ":" + name + "_ios_dyn_plugin2_resources_test",
            ":" + name + "_ios_shared_dyn_aggregator_test",
        ],
    )
