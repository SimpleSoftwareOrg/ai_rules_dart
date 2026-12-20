"""Tests of a plugin spoke's own SwiftPM resource bundles (`flutter_pub_swiftpm_own.bzl`, #282)."""

load("@bazel_skylib//lib:partial.bzl", "partial")
load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("//flutter/private:flutter_pub_swiftpm_own.bzl", "swiftpm_own_content", "swiftpm_own_plan")

_MANIFEST = "ios/fake/Sources/fake/Resources/PrivacyInfo.xcprivacy"

_SPEC = json.encode({
    "own": {
        "name": "fake",
        "products": {},
        "traits": [],
        "targets": {
            "fake": {
                "c99name": "fake",
                "deps": [],
                "kind": "clang",
                "path": "Sources/fake",
                "public_header_files": ["F.h"],
                "public_headers": "include",
                "resources": [{"path": "Resources/PrivacyInfo.xcprivacy", "rule": "process"}],
                "settings": [],
                "sources": ["F.m"],
            },
            "plain": {"c99name": "plain", "deps": [], "kind": "swift", "path": "Sources/plain", "resources": [], "settings": [], "sources": ["P.swift"]},
        },
    },
    "root": "ios/fake",
})

def _path(files, path, dirs = {}):
    return struct(
        exists = path in files or path in dirs,
        is_dir = path in dirs,
        basename = path.rsplit("/", 1)[-1],
        readdir = lambda: [_path(files, child, dirs = dirs) for child in dirs.get(path, [])],
        get_child = lambda *parts: _path(files, path + "/" + "/".join(parts), dirs = dirs),
    )

def _ctx(spec, written = None, files = None, dirs = None, execute = None, macos_spec = ""):
    all_files = {_MANIFEST: True}
    if files:
        all_files.update(files)
    all_dirs = dirs or {}
    written = {} if written == None else written
    return struct(
        attr = struct(swiftpm_own = spec, swiftpm_own_macos = macos_spec),
        path = lambda p: _path(all_files, str(p), dirs = all_dirs),
        file = lambda p, content: written.update({p: content}),
        execute = execute or (lambda _cmd: struct(return_code = 1, stdout = "", stderr = "")),
    )

_CONTENT = """load("@rules_flutter//flutter:defs.bzl", "flutter_plugin")

flutter_plugin(
    name = "fake",
    visibility = ["//visibility:public"],
)
"""

def _plan_test_impl(ctx):
    env = unittest.begin(ctx)

    # A spoke whose plugin has no `own` is not changed.
    asserts.equals(env, None, swiftpm_own_plan(_ctx(""), "fake"))

    plan = swiftpm_own_plan(_ctx(_SPEC), "fake")

    # The bundle is `<Package>_<Target>.bundle`, made from the file under the plugin's SwiftPM directory.
    asserts.true(env, 'bundle = "fake_fake.bundle"' in plan.text, plan.text)
    asserts.true(env, "'" + _MANIFEST + "'" in plan.text.replace('"', "'"), plan.text)
    asserts.false(env, "plain" in plan.text, plan.text)

    # The manifest the bundle holds is the plugin's own, so the spoke drops it from the loose ones.
    asserts.equals(env, [_MANIFEST], plan.owned)
    asserts.equals(env, [":_fake__own_fake__apple_resources"], plan.carriers)
    asserts.true(env, "flutter_apple_plugin_resources(" in plan.text and 'lib = ":fake_bundle"' in plan.text, plan.text)

    # The Clang target's accessor is written into the spoke, and its library is in the BUILD text (#892).
    written = {}
    plan = swiftpm_own_plan(_ctx(_SPEC, written), "fake")
    asserts.equals(env, ["_swiftpm_own/fake/fake_resource_bundle_accessor.h", "_swiftpm_own/fake/fake_resource_bundle_accessor.m"], sorted(written.keys()))
    asserts.equals(env, [struct(label = ":fake_resource_accessor", header = "fake_resource_bundle_accessor.h")], plan.accessors)
    asserts.true(env, 'name = "fake_resource_accessor"' in plan.text, plan.text)

    # An `own` package with unknown optional keys and a binary target without `path` (#565) still plans its resources.
    with_binary = json.decode(_SPEC)
    with_binary["own"]["binary_targets"] = {"OwnBin": {"url": "https://example.com/b.zip", "checksum": "0"}}
    with_binary["own"]["targets"]["OwnBin"] = {"kind": "binary", "url": "https://example.com/b.zip", "checksum": "0"}
    bin_plan = swiftpm_own_plan(_ctx(json.encode(with_binary)), "fake")
    asserts.equals(env, [_MANIFEST], bin_plan.owned)

    # An `own` package with remote `binary_targets` plans `binary_labels` and works without resources too.
    bin_only = {
        "own": {
            "name": "bin_plugin",
            "products": {},
            "traits": [],
            "targets": {},
            "binary_targets": {
                "RemoteSDK": {"url": "https://example.com/RemoteSDK.zip", "checksum": "a" * 64},
            },
        },
        "root": "ios/bin_plugin",
        "binary_repos": {"RemoteSDK": "swift_binary_own_RemoteSDK_" + "a" * 64},
    }
    remote_plan = swiftpm_own_plan(_ctx(json.encode(bin_only)), "bin_plugin")
    asserts.equals(env, [], remote_plan.carriers)
    asserts.equals(env, {"RemoteSDK": "@swift_binary_own_RemoteSDK_" + "a" * 64 + "//:RemoteSDK"}, remote_plan.binary_labels)
    asserts.equals(env, _CONTENT, swiftpm_own_content(_CONTENT, "bin_plugin", remote_plan))

    # A local `path:` binary target emits `filegroup` + `flutter_apple_xcframework_import` inside the spoke without downloading.
    xcfw = "ios/bin_plugin/Frameworks/LocalSDK.xcframework"
    slice_dir = xcfw + "/ios-arm64"
    fw_dir = slice_dir + "/LocalSDK.framework"
    bin_file = fw_dir + "/LocalSDK"
    local_dirs = {
        xcfw: [slice_dir],
        slice_dir: [fw_dir],
        fw_dir: [bin_file],
    }
    local_files = {xcfw: True, bin_file: True}
    local_only = {
        "own": {
            "name": "bin_plugin",
            "products": {},
            "traits": [],
            "targets": {},
            "binary_targets": {
                "LocalSDK": {"path": "Frameworks/LocalSDK.xcframework"},
            },
        },
        "root": "ios/bin_plugin",
    }
    local_plan = swiftpm_own_plan(
        _ctx(
            json.encode(local_only),
            files = local_files,
            dirs = local_dirs,
            execute = lambda _cmd: struct(return_code = 0, stdout = "cf fa ed fe 00 00 00 00 00 00 00 00 06 00 00 00 00 00 00 00 00 00 00 00\n", stderr = ""),
        ),
        "bin_plugin",
    )
    asserts.equals(env, "", local_plan.binary_error)
    asserts.equals(env, {"LocalSDK": ":_bin_plugin__own_bin_LocalSDK"}, local_plan.binary_labels)
    rendered_local = swiftpm_own_content(_CONTENT, "bin_plugin", local_plan)
    asserts.true(env, 'load("@rules_flutter//flutter:ios.bzl", "flutter_apple_xcframework_import")' in rendered_local, rendered_local)
    asserts.true(env, 'name = "_bin_plugin__own_bin_LocalSDK.xcframework"' in rendered_local, rendered_local)
    asserts.true(env, 'linkage = "dynamic"' in rendered_local, rendered_local)
    asserts.true(env, "ios/bin_plugin/Frameworks/LocalSDK.xcframework/**" in rendered_local, rendered_local)

    # A regular file (not a directory) named `.xcframework` reports a clean error instead of calling readdir.
    file_plan = swiftpm_own_plan(_ctx(json.encode(local_only), files = {xcfw: True}, dirs = {}), "bin_plugin")
    asserts.true(env, "is not a directory" in file_plan.binary_error, file_plan.binary_error)

    # Own binary targets on macOS are refused (supported on iOS only) rather than silently skipped.
    macos_local = dict(local_only, root = "macos/bin_plugin")
    macos_plan = swiftpm_own_plan(_ctx("", macos_spec = json.encode(macos_local)), "bin_plugin", platform = "macos")
    asserts.equals(env, {}, macos_plan.binary_labels)
    asserts.equals(env, "", macos_plan.text)
    asserts.equals(
        env,
        'Flutter plugin "bin_plugin": binary target "LocalSDK" of its own macOS `Package.swift` is supported on iOS only (see #565).',
        macos_plan.binary_error,
    )

    return unittest.end(env)

_plan_test = unittest.make(_plan_test_impl)

def _content_test_impl(ctx):
    env = unittest.begin(ctx)
    plan = swiftpm_own_plan(_ctx(_SPEC), "fake")

    # No model package resources: `ios_libs` is new, and holds the carrier on iOS only.
    plain = swiftpm_own_content(_CONTENT, "fake", plan)
    asserts.true(env, plain.startswith("load(") and "flutter_apple_plugin_resources.bzl" in plain.split("\n\n")[0], plain)
    asserts.true(env, '    ios_libs = select({\n        "@platforms//os:ios": [":_fake__own_fake__apple_resources"],\n        "//conditions:default": [],\n    }),\n' in plain, plain)

    # With them, the carrier joins the resources of the model packages in the same branch.
    linked = _CONTENT.replace('    name = "fake",\n', '    name = "fake",\n    ios_libs = select({\n        "@platforms//os:ios": [":_fake_apple_ios__apple_resources"],\n        "//conditions:default": [],\n    }),\n')
    joined = swiftpm_own_content(linked, "fake", plan)
    asserts.equals(env, 1, joined.count("ios_libs"))
    asserts.true(env, '[":_fake_apple_ios__apple_resources", ":_fake__own_fake__apple_resources"]' in joined, joined)

    # The plugin's iOS library depends on the accessor and compiles with `-include` of its header, as stock compiles
    # the target (#892).
    library = 'flutter_apple_plugin_library(\n    name = "fake_apple_ios",\n    srcs = glob(\n        ["ios/**/*.m"],\n    ),\n    visibility = ["//visibility:public"],\n)\n'
    built = swiftpm_own_content(_CONTENT + library, "fake", plan)
    ios = built[built.index('    name = "fake_apple_ios",\n'):]
    ios = ios[:ios.index("\n)")]
    asserts.true(env, '    objc_copts = ["-include", "fake_resource_bundle_accessor.h"],\n' in ios, ios)
    asserts.true(env, '    deps = [\n        ":fake_resource_accessor",\n    ],\n' in ios, ios)
    asserts.true(env, 'srcs = glob(\n        ["ios/**/*.m"],\n    ),' in ios, ios)
    asserts.equals(env, 1, built.count("objc_copts"))

    # A library that already has `deps` (the model packages it links) gets the accessor in that list.
    linked_library = library.replace("    visibility = ", '    deps = [\n        "@swift_x//:X",\n    ],\n    visibility = ')
    built = swiftpm_own_content(_CONTENT + linked_library, "fake", plan)
    asserts.true(env, '    deps = [\n        ":fake_resource_accessor",\n        "@swift_x//:X",\n    ],\n' in built, built)
    asserts.equals(env, 1, built.count("deps = ["))

    # A spoke without the plugin's iOS library is not changed beyond the resources.
    asserts.equals(env, plain, swiftpm_own_content(_CONTENT, "fake", plan))

    # When the plugin's iOS library already has `objc_copts` (from target cSettings/cxxSettings),
    # the accessor `-include` flags merge into that single `objc_copts` attribute in front of the
    # existing flags instead of emitting a duplicate keyword argument.
    multiline_objc = library.replace(
        "    visibility = ",
        '    objc_copts = [\n        "-DLIBRARY_VERSION=\\"17.0.1\\"",\n        "-DLIBRARY_NAME=\\"flutter-fire-fcm\\"",\n    ],\n    visibility = ',
    )
    built = swiftpm_own_content(_CONTENT + multiline_objc, "fake", plan)
    ios = built[built.index('    name = "fake_apple_ios",\n'):]
    asserts.equals(env, 1, ios.count("objc_copts"), ios)
    asserts.true(
        env,
        '    objc_copts = [\n        "-include",\n        "fake_resource_bundle_accessor.h",\n        "-DLIBRARY_VERSION=\\"17.0.1\\"",\n        "-DLIBRARY_NAME=\\"flutter-fire-fcm\\"",\n    ],\n' in ios,
        ios,
    )

    # A library with both unconditional flags and a trailing `select(...)` merges cleanly too.
    mixed_objc = library.replace(
        "    visibility = ",
        '    objc_copts = [\n        "-DCXX_DEF",\n    ] +\n    select({\n        "@platforms//os:ios": [\n            "-DIOS_ONLY",\n        ],\n        "//conditions:default": [],\n    }),\n    visibility = ',
    )
    built = swiftpm_own_content(_CONTENT + mixed_objc, "fake", plan)
    asserts.equals(env, 1, built.count("objc_copts"), built)
    asserts.true(
        env,
        '    objc_copts = [\n        "-include",\n        "fake_resource_bundle_accessor.h",\n        "-DCXX_DEF",\n    ] +\n    select({\n        "@platforms//os:ios": [\n            "-DIOS_ONLY",\n        ],\n        "//conditions:default": [],\n    }),\n' in built,
        built,
    )

    # A library whose `objc_copts` is a bare `select(...)` prepends `-include` before it.
    select_only_objc = library.replace(
        "    visibility = ",
        '    objc_copts = select({\n        "@platforms//os:ios": [\n            "-DIOS_ONLY",\n        ],\n        "//conditions:default": [],\n    }),\n    visibility = ',
    )
    built = swiftpm_own_content(_CONTENT + select_only_objc, "fake", plan)
    asserts.equals(env, 1, built.count("objc_copts"), built)
    asserts.true(
        env,
        '    objc_copts = [\n        "-include",\n        "fake_resource_bundle_accessor.h",\n    ] +\n    select({\n        "@platforms//os:ios": [\n            "-DIOS_ONLY",\n        ],\n        "//conditions:default": [],\n    }),\n' in built,
        built,
    )

    # A single-line `objc_copts` list prepends `-include` inside the list.
    inline_objc = library.replace("    visibility = ", '    objc_copts = ["-DEXISTING"],\n    visibility = ')
    built = swiftpm_own_content(_CONTENT + inline_objc, "fake", plan)
    asserts.equals(env, 1, built.count("objc_copts"), built)
    asserts.true(env, '    objc_copts = ["-include", "fake_resource_bundle_accessor.h", "-DEXISTING"],\n' in built, built)

    # An `own` package with remote `binary_targets` plans `binary_labels` and works without resources too.
    bin_only = {
        "own": {
            "name": "bin_plugin",
            "products": {},
            "traits": [],
            "targets": {},
            "binary_targets": {
                "RemoteSDK": {"url": "https://example.com/RemoteSDK.zip", "checksum": "a" * 64},
            },
        },
        "root": "ios/bin_plugin",
        "binary_repos": {"RemoteSDK": "swift_binary_own_RemoteSDK_" + "a" * 64},
    }
    remote_plan = swiftpm_own_plan(_ctx(json.encode(bin_only)), "bin_plugin")
    asserts.equals(env, [], remote_plan.carriers)
    asserts.equals(env, {"RemoteSDK": "@swift_binary_own_RemoteSDK_" + "a" * 64 + "//:RemoteSDK"}, remote_plan.binary_labels)
    asserts.equals(env, _CONTENT, swiftpm_own_content(_CONTENT, "bin_plugin", remote_plan))

    # A local `path:` binary target emits `filegroup` + `flutter_apple_xcframework_import` inside the spoke without downloading.
    xcfw = "ios/bin_plugin/Frameworks/LocalSDK.xcframework"
    slice_dir = xcfw + "/ios-arm64"
    fw_dir = slice_dir + "/LocalSDK.framework"
    bin_file = fw_dir + "/LocalSDK"
    local_dirs = {
        xcfw: [slice_dir],
        slice_dir: [fw_dir],
        fw_dir: [bin_file],
    }
    local_files = {xcfw: True, bin_file: True}
    local_only = {
        "own": {
            "name": "bin_plugin",
            "products": {},
            "traits": [],
            "targets": {},
            "binary_targets": {
                "LocalSDK": {"path": "Frameworks/LocalSDK.xcframework"},
            },
        },
        "root": "ios/bin_plugin",
    }
    local_plan = swiftpm_own_plan(
        _ctx(
            json.encode(local_only),
            files = local_files,
            dirs = local_dirs,
            execute = lambda _cmd: struct(return_code = 0, stdout = "cf fa ed fe 00 00 00 00 00 00 00 00 06 00 00 00 00 00 00 00 00 00 00 00\n", stderr = ""),
        ),
        "bin_plugin",
    )
    asserts.equals(env, "", local_plan.binary_error)
    asserts.equals(env, {"LocalSDK": ":_bin_plugin__own_bin_LocalSDK"}, local_plan.binary_labels)
    rendered_local = swiftpm_own_content(_CONTENT, "bin_plugin", local_plan)
    asserts.true(env, 'load("@rules_flutter//flutter:ios.bzl", "flutter_apple_xcframework_import")' in rendered_local, rendered_local)
    asserts.true(env, 'name = "_bin_plugin__own_bin_LocalSDK.xcframework"' in rendered_local, rendered_local)
    asserts.true(env, 'linkage = "dynamic"' in rendered_local, rendered_local)
    asserts.true(env, "ios/bin_plugin/Frameworks/LocalSDK.xcframework/**" in rendered_local, rendered_local)

    return unittest.end(env)

_content_test = unittest.make(_content_test_impl)

def swiftpm_own_spoke_test_suite(name):
    unittest.suite(
        name,
        partial.make(_plan_test, size = "small"),
        partial.make(_content_test, size = "small"),
    )
