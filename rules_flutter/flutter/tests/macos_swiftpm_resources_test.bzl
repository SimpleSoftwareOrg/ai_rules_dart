"""Analysis and unit tests for macOS SwiftPM resource bundles (#566)."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_apple//apple:macos.bzl", "macos_application")
load("@rules_apple//apple:resources.bzl", "apple_bundle_import", "apple_resource_bundle")
load("@rules_cc//cc:objc_library.bzl", "objc_library")
load("//flutter:defs.bzl", "flutter_plugin")
load("//flutter:providers.bzl", "FlutterApplicationInfo", "FlutterInfo")
load("//flutter/private:flutter_apple_plugin_resources.bzl", "flutter_apple_plugin_resources")
load("//flutter/private:flutter_apple_plugins_aggregator.bzl", "flutter_apple_plugins_aggregator")
load("//flutter/private:flutter_pub_apple.bzl", "apple_plugin_targets", "with_apple_swiftpm_deps")
load("//flutter/private:flutter_pub_swiftpm_own.bzl", "swiftpm_own_content", "swiftpm_own_plan")
load("//flutter/private:swiftpm_resource_bundle.bzl", "swiftpm_resource_bundle")

visibility(["//flutter/tests/..."])

_F = "//flutter/tests/swiftpm_resources_fixture:"

def _apple_config_settings(platform):
    """Config settings that analyse an iOS or macOS target off macOS."""
    return {
        "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:macos_arm64"))],
        "//command_line_option:platforms": str(Label("//flutter/platforms:%s_arm64" % platform)),
        "//command_line_option:xcode_version_config": str(Label("//flutter/tests:ios_test_fake_xcode_config")),
        str(Label("//flutter:profile")): False,
    }

def _bundle_layout_test_impl(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    paths = sorted([f.short_path for f in tut[DefaultInfo].files.to_list()])
    for expected in ctx.attr.expected_suffixes:
        matched = [p for p in paths if p.endswith(expected)]
        asserts.true(env, bool(matched), "expected file ending with %r in %s" % (expected, paths))
    for unexpected in ctx.attr.unexpected_suffixes:
        matched = [p for p in paths if p.endswith(unexpected)]
        asserts.false(env, bool(matched), "unexpected file ending with %r in %s" % (unexpected, paths))
    return analysistest.end(env)

_macos_bundle_layout_test = analysistest.make(
    _bundle_layout_test_impl,
    attrs = {
        "expected_suffixes": attr.string_list(),
        "unexpected_suffixes": attr.string_list(),
    },
    config_settings = _apple_config_settings("macos"),
)

_ios_bundle_layout_test = analysistest.make(
    _bundle_layout_test_impl,
    attrs = {
        "expected_suffixes": attr.string_list(),
        "unexpected_suffixes": attr.string_list(),
    },
    config_settings = _apple_config_settings("ios"),
)

def _duplicate_dest_failure_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "duplicate resource destination")
    return analysistest.end(env)

_duplicate_dest_failure_test = analysistest.make(
    _duplicate_dest_failure_test_impl,
    expect_failure = True,
    config_settings = _apple_config_settings("macos"),
)

def _fake_multi_app_impl(ctx):
    return [
        FlutterApplicationInfo(
            aot_strip = False,
            apple_plugin_libraries = depset(
                transitive = [p[FlutterInfo].apple_plugin_libraries for p in ctx.attr.plugins],
            ),
        ),
    ]

_fake_multi_app = rule(
    implementation = _fake_multi_app_impl,
    attrs = {"plugins": attr.label_list(mandatory = True, providers = [FlutterInfo])},
)

def _duplicate_bundle_aggregator_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "duplicate resource bundle `Pkg_Colliding.bundle`")
    return analysistest.end(env)

_duplicate_bundle_aggregator_test = analysistest.make(
    _duplicate_bundle_aggregator_test_impl,
    expect_failure = True,
    config_settings = _apple_config_settings("macos"),
)

def _macos_app_bundle_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    counted = {}
    for action in actions:
        counted[action.mnemonic] = counted.get(action.mnemonic, 0) + 1
    all_mnemonics = sorted(counted.keys())
    for mnemonic, want in ctx.attr.expected_mnemonics.items():
        asserts.equals(env, int(want), counted.get(mnemonic, 0), "actions %s in %s" % (mnemonic, all_mnemonics))
    momc = counted.get("MomCompile", 0) + counted.get("DatamodelCompile", 0)
    asserts.equals(env, ctx.attr.expected_momc, momc, "one model compile per .xcdatamodeld in %s" % all_mnemonics)

    # Verify compiled macOS actions target macosx/mac, never iphoneos/iphone.
    for action in actions:
        if action.mnemonic not in ("AssetCatalogCompile", "StoryboardCompile", "XibCompile", "CompileXCStrings"):
            continue
        argv_text = " ".join([str(a) for a in (action.argv or [])])
        if action.mnemonic == "AssetCatalogCompile":
            asserts.true(env, "--platform macosx" in argv_text, "%s did not target macosx: %s" % (action.mnemonic, argv_text))
        elif action.mnemonic in ("StoryboardCompile", "XibCompile"):
            asserts.true(env, "--target-device mac" in argv_text, "%s did not target mac: %s" % (action.mnemonic, argv_text))
        asserts.false(env, "iphone" in argv_text, "%s targeted iphone: %s" % (action.mnemonic, argv_text))

    # Inspect the BundleApp / BundleTool control file written by ctx.actions.write.
    control_contents = [
        getattr(action, "content", "")
        for action in actions
        if getattr(action, "content", "") and "bundle_merge_files" in getattr(action, "content", "")
    ]
    asserts.true(env, bool(control_contents), "expected bundletool control file in %s" % all_mnemonics)
    control = "\n".join(control_contents)
    for dest in ctx.attr.expected_bundle_dests:
        asserts.true(env, dest in control, "expected %r in bundletool control:\n%s" % (dest, control))
    asserts.false(env, "Contents/Frameworks/" in control, "bundle must not be placed in Frameworks:\n%s" % control)
    return analysistest.end(env)

_macos_app_bundle_test = analysistest.make(
    _macos_app_bundle_test_impl,
    attrs = {
        "expected_bundle_dests": attr.string_list(),
        "expected_mnemonics": attr.string_dict(),
        "expected_momc": attr.int(default = 0),
    },
    config_settings = _apple_config_settings("macos"),
)

def _own_macos_wiring_test_impl(ctx):
    env = unittest.begin(ctx)
    plugin = "shared_prefs"

    ios_spec = json.encode({
        "own": {
            "name": "shared_prefs",
            "products": {},
            "targets": {
                "shared_prefs": {
                    "c99name": "shared_prefs",
                    "deps": [],
                    "kind": "swift",
                    "path": "Sources/shared_prefs",
                    "resources": [{"path": "Resources/PrivacyInfo.xcprivacy", "rule": "process"}],
                    "settings": [],
                    "sources": ["Plugin.swift"],
                },
            },
            "traits": [],
        },
        "root": "ios/shared_prefs",
    })
    macos_spec = json.encode({
        "own": {
            "name": "shared_prefs",
            "products": {},
            "targets": {
                "shared_prefs": {
                    "c99name": "shared_prefs",
                    "deps": [],
                    "kind": "clang",
                    "path": "Sources/shared_prefs",
                    "resources": [
                        {"path": "Resources/PrivacyInfo.xcprivacy", "rule": "process"},
                        {"path": "Resources/de.lproj", "rule": "process"},
                    ],
                    "settings": [],
                    "sources": ["Plugin.m"],
                },
            },
            "traits": [],
        },
        "root": "macos/shared_prefs",
    })

    # Also note that SwiftPM own uses `path` joined to `root`; check matching paths.
    ios_file = "ios/shared_prefs/Sources/shared_prefs/Resources/PrivacyInfo.xcprivacy"
    macos_priv = "macos/shared_prefs/Sources/shared_prefs/Resources/PrivacyInfo.xcprivacy"
    macos_de = "macos/shared_prefs/Sources/shared_prefs/Resources/de.lproj/Localizable.strings"

    def _fake_path(p):
        s = str(p)
        if s == "macos/shared_prefs/Sources/shared_prefs/Resources/de.lproj":
            return struct(
                exists = True,
                is_dir = True,
                basename = "de.lproj",
                readdir = lambda: [struct(exists = True, is_dir = False, basename = "Localizable.strings", readdir = lambda: [])],
            )
        return struct(
            exists = s in (ios_file, macos_priv),
            is_dir = False,
            basename = s.rsplit("/", 1)[-1],
            readdir = lambda: [],
        )

    fake_ctx = struct(
        attr = struct(swiftpm_own = ios_spec, swiftpm_own_macos = macos_spec),
        path = _fake_path,
        file = lambda _p, _content: None,
    )
    own_ios = swiftpm_own_plan(fake_ctx, plugin, platform = "ios")
    own_macos = swiftpm_own_plan(fake_ctx, plugin, platform = "macos")
    asserts.true(env, own_ios != None and own_macos != None)
    asserts.equals(env, [ios_file], own_ios.owned)
    asserts.equals(env, sorted([macos_priv, macos_de]), own_macos.owned)

    plugin_head = 'flutter_plugin(\n    name = "shared_prefs",\n    visibility = ["//visibility:public"],\n)\n'
    base = (
        plugin_head +
        apple_plugin_targets(plugin, ["macos/shared_prefs/Classes"], [], "macos") +
        "\n" +
        apple_plugin_targets(plugin, ["ios/shared_prefs/Classes"], [], "ios")
    )
    base = with_apple_swiftpm_deps(base, plugin, ["@swift_mac//:MacPkg"], ["@swift_ios//:IosPkg"])
    rendered = swiftpm_own_content(base, plugin, own_ios)
    rendered = swiftpm_own_content(rendered, plugin, own_macos)

    # Both ios_libs and macos_libs hold model + own resources without colliding target names or duplicate loads.
    asserts.true(env, ':_shared_prefs_apple_macos__apple_resources", ":_shared_prefs__own_shared_prefs_macos__apple_resources"' in rendered, rendered)
    asserts.true(env, ':_shared_prefs_apple_ios__apple_resources", ":_shared_prefs__own_shared_prefs__apple_resources"' in rendered, rendered)
    asserts.true(env, 'name = "shared_prefs_macos_resources",' in rendered, rendered)
    asserts.true(env, 'platform = "macos",' in rendered, rendered)
    asserts.true(env, 'target_compatible_with = ["@platforms//os:macos"],' in rendered, rendered)
    asserts.true(env, '":shared_prefs_macos_resource_accessor"' in rendered, rendered)
    asserts.true(env, '"shared_prefs_macos_resource_bundle_accessor.h"' in rendered, rendered)
    asserts.equals(env, 1, rendered.count('load("@rules_flutter//flutter/private:flutter_apple_plugin_resources.bzl"'), rendered)
    asserts.equals(env, 1, rendered.count('load("@rules_flutter//flutter/private:swiftpm_resource_bundle.bzl"'), rendered)
    return unittest.end(env)

_own_macos_wiring_test = unittest.make(_own_macos_wiring_test_impl)

def macos_swiftpm_resources_test_suite(name):
    """Defines tests for macOS SwiftPM resource bundles (#566).

    Args:
      name: Name prefix for the generated test targets and suite.
    """
    write_file(
        name = name + "_privacy",
        out = name + "_PrivacyInfo.xcprivacy",
        content = ["<plist version=\"1.0\"><dict/></plist>"],
        tags = ["manual"],
    )
    write_file(
        name = name + "_lproj_strings",
        out = name + "_Localizable.strings",
        content = ["\"ok\" = \"OK\";"],
        tags = ["manual"],
    )
    write_file(
        name = name + "_dup_a",
        out = name + "_dup_a.txt",
        content = ["a"],
        tags = ["manual"],
    )
    write_file(
        name = name + "_dup_b",
        out = name + "_dup_b.txt",
        content = ["b"],
        tags = ["manual"],
    )

    # 1. Plain bundle layout with `platform = "auto"` and localized `.lproj` paths.
    swiftpm_resource_bundle(
        name = name + "_plain_auto",
        bundle = "Pkg_Plain.bundle",
        files = [":" + name + "_privacy", ":" + name + "_lproj_strings"],
        dests = ["PrivacyInfo.xcprivacy", "de.lproj/Localizable.strings"],
        info = "<plist version=\"1.0\"><dict/></plist>",
        tags = ["manual"],
    )
    _macos_bundle_layout_test(
        name = name + "_macos_layout_auto_test",
        target_under_test = ":" + name + "_plain_auto",
        expected_suffixes = [
            "Pkg_Plain.bundle/Contents/Info.plist",
            "Pkg_Plain.bundle/Contents/Resources/PrivacyInfo.xcprivacy",
            "Pkg_Plain.bundle/Contents/Resources/de.lproj/Localizable.strings",
        ],
        unexpected_suffixes = [
            "Pkg_Plain.bundle/Info.plist",
            "Pkg_Plain.bundle/PrivacyInfo.xcprivacy",
        ],
        size = "small",
    )
    _ios_bundle_layout_test(
        name = name + "_ios_layout_auto_test",
        target_under_test = ":" + name + "_plain_auto",
        expected_suffixes = [
            "Pkg_Plain.bundle/Info.plist",
            "Pkg_Plain.bundle/PrivacyInfo.xcprivacy",
            "Pkg_Plain.bundle/de.lproj/Localizable.strings",
        ],
        unexpected_suffixes = [
            "Pkg_Plain.bundle/Contents/Info.plist",
            "Pkg_Plain.bundle/Contents/Resources/PrivacyInfo.xcprivacy",
        ],
        size = "small",
    )

    # 2. Duplicate destination inside one bundle fails analysis cleanly.
    swiftpm_resource_bundle(
        name = name + "_dup_dest_bundle",
        bundle = "Pkg_Dup.bundle",
        files = [":" + name + "_dup_a", ":" + name + "_dup_b"],
        dests = ["same.txt", "same.txt"],
        info = "<plist version=\"1.0\"><dict/></plist>",
        platform = "macos",
        tags = ["manual"],
    )
    _duplicate_dest_failure_test(
        name = name + "_duplicate_dest_failure_test",
        target_under_test = ":" + name + "_dup_dest_bundle",
        size = "small",
    )

    # 3. Full macos_application bundling compiled + plain SwiftPM resource bundles into Contents/Resources/.
    write_file(
        name = name + "_main",
        out = name + "_main.m",
        content = ["int main(void) { return 0; }"],
        tags = ["manual"],
    )
    write_file(
        name = name + "_app_plist",
        out = name + "_app_Info.plist",
        content = ["""<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleName</key><string>T</string><key>CFBundleIdentifier</key><string>example.t</string><key>CFBundleVersion</key><string>1</string><key>CFBundleShortVersionString</key><string>1.0</string></dict></plist>"""],
        tags = ["manual"],
    )
    write_file(
        name = name + "_bundle_plist",
        out = name + "_bundle_Info.plist",
        content = ["""<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>swiftpm.t</string><key>CFBundleName</key><string>Pkg_Compiled</string><key>CFBundlePackageType</key><string>BNDL</string></dict></plist>"""],
        tags = ["manual"],
    )
    apple_resource_bundle(
        name = name + "_compiled_bundle",
        bundle_id = "swiftpm.pkg.compiled",
        bundle_name = "Pkg_Compiled",
        infoplists = [":" + name + "_bundle_plist"],
        resources = [
            _F + "catalog",
            _F + "Main.storyboard",
            _F + "View.xib",
            _F + "model",
            _F + "second_model",
            _F + "mapping",
            _F + "Localizable.xcstrings",
            _F + "Shader.metal",
            _F + "Tiny.mlmodel",
        ],
        tags = ["manual"],
    )
    apple_bundle_import(
        name = name + "_plain_import",
        bundle_imports = [":" + name + "_plain_auto"],
        tags = ["manual"],
    )
    objc_library(
        name = name + "_lib",
        srcs = [":" + name + "_main"],
        data = [":" + name + "_compiled_bundle", ":" + name + "_plain_import"],
        tags = ["manual"],
    )
    macos_application(
        name = name + "_macos_app",
        bundle_id = "example.t",
        infoplists = [":" + name + "_app_plist"],
        minimum_os_version = "13.0",
        deps = [":" + name + "_lib"],
        tags = ["manual"],
    )
    _macos_app_bundle_test(
        name = name + "_macos_app_bundle_test",
        target_under_test = ":" + name + "_macos_app",
        expected_mnemonics = {
            "AssetCatalogCompile": "1",
            "StoryboardCompile": "1",
            "StoryboardLink": "1",
            "XibCompile": "1",
            "MappingModelCompile": "1",
            "MlmodelCompile": "1",
            "CompileXCStrings": "1",
            "MetalCompile": "1",
            "MetallibCompile": "1",
        },
        expected_momc = 2,
        expected_bundle_dests = [
            "Contents/Resources/Pkg_Compiled.bundle",
            "Contents/Resources/Pkg_Plain.bundle",
            "Contents/Resources/Pkg_Plain.bundle/Contents/Info.plist",
            "Contents/Resources/Pkg_Plain.bundle/Contents/Resources/PrivacyInfo.xcprivacy",
            "Contents/Resources/Pkg_Plain.bundle/Contents/Resources/de.lproj/Localizable.strings",
        ],
        size = "small",
    )

    # 4. macos_application with direct `resources = [...]` places the bundle in Contents/Resources/.
    macos_application(
        name = name + "_macos_app_direct_res",
        bundle_id = "example.direct",
        infoplists = [":" + name + "_app_plist"],
        minimum_os_version = "13.0",
        resources = [":" + name + "_plain_import"],
        deps = [":" + name + "_main_only_lib"],
        tags = ["manual"],
    )
    objc_library(
        name = name + "_main_only_lib",
        srcs = [":" + name + "_main"],
        tags = ["manual"],
    )
    _macos_app_bundle_test(
        name = name + "_macos_app_direct_res_test",
        target_under_test = ":" + name + "_macos_app_direct_res",
        expected_mnemonics = {},
        expected_bundle_dests = [
            "Contents/Resources/Pkg_Plain.bundle",
            "Contents/Resources/Pkg_Plain.bundle/Contents/Info.plist",
            "Contents/Resources/Pkg_Plain.bundle/Contents/Resources/PrivacyInfo.xcprivacy",
        ],
        size = "small",
    )

    # 5. Two plugins contributing distinct targets with the same bundle name fail aggregation cleanly.
    swiftpm_resource_bundle(
        name = name + "_collide_bundle_one",
        bundle = "Pkg_Colliding.bundle",
        files = [":" + name + "_dup_a"],
        dests = ["file.txt"],
        info = "<plist version=\"1.0\"><dict/></plist>",
        platform = "macos",
        tags = ["manual"],
    )
    for suffix, bundle_target in [
        ("one", ":" + name + "_collide_bundle_one"),
        ("two", "//flutter/tests/swiftpm_resources_fixture:colliding_bundle"),
    ]:
        apple_bundle_import(
            name = name + "_collide_import_" + suffix,
            bundle_imports = [bundle_target],
            tags = ["manual"],
        )
        flutter_apple_plugin_resources(
            name = name + "_collide_res_" + suffix,
            lib = ":" + name + "_collide_import_" + suffix,
            target_compatible_with = ["@platforms//os:macos"],
            tags = ["manual"],
        )
        flutter_plugin(
            name = name + "_collide_plugin_" + suffix,
            macos_libs = select({
                "@platforms//os:macos": [":" + name + "_collide_res_" + suffix],
                "//conditions:default": [],
            }),
            package_name = "collide_" + suffix,
            platforms = ["macos"],
            tags = ["manual"],
        )
    _fake_multi_app(
        name = name + "_collide_app",
        plugins = [":" + name + "_collide_plugin_one", ":" + name + "_collide_plugin_two"],
        tags = ["manual"],
    )
    flutter_apple_plugins_aggregator(
        name = name + "_collide_aggregator",
        application = ":" + name + "_collide_app",
        platform = "macos",
        tags = ["manual"],
    )
    _duplicate_bundle_aggregator_test(
        name = name + "_duplicate_bundle_aggregator_test",
        target_under_test = ":" + name + "_collide_aggregator",
        size = "small",
    )

    _own_macos_wiring_test(name = name + "_own_macos_wiring", size = "small")

    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_macos_layout_auto_test",
            ":" + name + "_ios_layout_auto_test",
            ":" + name + "_duplicate_dest_failure_test",
            ":" + name + "_macos_app_bundle_test",
            ":" + name + "_macos_app_direct_res_test",
            ":" + name + "_duplicate_bundle_aggregator_test",
            ":" + name + "_own_macos_wiring",
        ],
    )
