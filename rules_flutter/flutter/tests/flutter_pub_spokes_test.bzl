"""Unit tests for `flutter_pub_spokes.bzl`: hosted, git, and path spoke attribute parity."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("//flutter/private:flutter_pub_spokes.bzl", "emit_hub_package_spokes", "hub_swiftpm_own", "hub_swiftpm_own_macos")
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

def _own_entry(name):
    return {
        "name": name,
        "products": {},
        "targets": {
            name: {
                "kind": "clang",
                "c99name": name,
                "path": "Sources/" + name,
                "sources": [name + ".m"],
                "public_headers": "include",
                "public_header_files": [],
                "settings": [],
                "deps": [],
                "resources": [{"path": "Resources/PrivacyInfo.xcprivacy", "rule": "process"}],
            },
        },
        "traits": [],
    }

def _mock_model_json():
    return json.encode({
        "schema": 2,
        "toolchain": {
            "swift": "6.0",
            "manifest_choice": {},
        },
        "inputs": {
            "Package.resolved": "",
            "manifests": {},
            "host_inputs": {
                "env": [],
                "files": {},
            },
        },
        "roots": {
            "flutter_pub:hosted_own": "ios/hosted_own",
            "flutter_pub:git_own": "darwin/git_own",
            "flutter_pub:path_own": "ios",
            "flutter_pub:git_plain": "ios",
        },
        "packages": {},
        "plugins": {
            "hosted_own": {
                "products": [],
                "own": _own_entry("hosted_own"),
            },
            "git_own": {
                "products": [],
                "own": _own_entry("git_own"),
            },
            "path_own": {
                "products": [],
                "own": _own_entry("path_own"),
            },
            "git_plain": {
                "products": [],
            },
        },
        "sdk_aliases": {},
        "overlap_unchecked": [],
    })

def _mock_ctx(text, exists = True):
    return struct(
        path = lambda label: struct(exists = exists, label = label),
        watch = lambda _path: None,
        read = lambda _path: text,
    )

def _hub_swiftpm_own_test_impl(ctx):
    """Verify `hub_swiftpm_own` extracts `own` and `root` only for plugins declaring `own`."""
    env = unittest.begin(ctx)

    empty_ctx = struct(
        path = lambda _label: fail("unexpected path"),
        watch = lambda _path: fail("unexpected watch"),
        read = lambda _path: fail("unexpected read"),
    )
    asserts.equals(env, {}, hub_swiftpm_own(empty_ctx, struct(swiftpm_model = None)))
    asserts.equals(env, {}, hub_swiftpm_own(_mock_ctx("", exists = False), struct(swiftpm_model = "//:swiftpm_model.json")))
    asserts.equals(env, {}, hub_swiftpm_own(_mock_ctx("   \n"), struct(swiftpm_model = "//:swiftpm_model.json")))

    model_json = _mock_model_json()
    found = hub_swiftpm_own(
        _mock_ctx(model_json),
        struct(swiftpm_model = "//:swiftpm_model.json"),
        checks_by_model = {"//:swiftpm_model.json": '{"swift":"6.0"}'},
    )
    asserts.equals(env, ["git_own", "hosted_own", "path_own"], sorted(found.keys()))
    asserts.false(env, "git_plain" in found)

    decoded_git = json.decode(found["git_own"])
    asserts.equals(env, "darwin/git_own", decoded_git["root"])
    asserts.equals(env, _own_entry("git_own"), decoded_git["own"])
    asserts.equals(env, '{"swift":"6.0"}', decoded_git["version_check"])
    return unittest.end(env)

_hub_swiftpm_own_test = unittest.make(_hub_swiftpm_own_test_impl)

def _spoke_attr_parity_test_impl(ctx):
    """Verify hosted, git, and path spokes receive identical shared attrs including `swiftpm_own`."""
    env = unittest.begin(ctx)

    model_json = _mock_model_json()
    pub_tag = struct(
        name = "deps",
        lock = "//:pubspec.lock",
        swift_package_resolved = "//:Package.resolved",
        swiftpm_model = "//:swiftpm_model.json",
        swiftpm_model_macos = "//:swiftpm_model_macos.json",
        ios_plugin_defines = {
            "hosted_own": ["HOSTED_DEF=1"],
            "git_own": ["GIT_DEF=1"],
            "path_own": ["PATH_DEF=1"],
        },
        ios_plugin_deps = {
            "hosted_own": "//third_party:hosted",
            "git_own": "//third_party:git",
            "path_own": "//third_party:path",
        },
    )
    swiftpm_own = hub_swiftpm_own(_mock_ctx(model_json), pub_tag)
    swiftpm_own_macos = hub_swiftpm_own_macos(_mock_ctx(model_json), pub_tag)

    hub = struct(
        hub_name = "deps",
        pub_tag = pub_tag,
        has_standalone_swiftpm_model = False,
        has_standalone_swiftpm_model_macos = False,
        apple_plugin_defines = pub_tag.ios_plugin_defines,
        apple_plugin_deps = pub_tag.ios_plugin_deps,
        windows_plugin_link_libs = {
            "hosted_own": ["ws2_32.lib"],
            "git_own": [],
            "path_own": ["advapi32.lib"],
        },
        overlay_roots = ["//ext:BUILD.bazel"],
        hosted = {
            "hosted_own": struct(version = "1.0.0", sha256 = "a" * 64),
            "scc_pkg": struct(version = "1.0.0", sha256 = "b" * 64),
        },
        git = {
            "git_own": struct(version = "2.0.0", url = "https://example.com/git_own.git", resolved_ref = "0" * 40, path = "packages/git_own"),
            "git_plain": struct(version = "1.2.3", url = "https://example.com/git_plain.git", resolved_ref = "1" * 40, path = "."),
        },
        path_pkgs = {
            "path_own": struct(path = "plugins/path_own", version = "0.1.0"),
        },
    )
    plans = {
        "hosted_own": {"archive_url": "https://pub.dev/hosted_own.tar.gz"},
        "scc_pkg": {"archive_url": "https://pub.dev/scc_pkg.tar.gz"},
    }
    graph = struct(
        raw = {
            "hosted_own": ["scc_pkg"],
            "git_own": ["scc_pkg"],
            "path_own": ["scc_pkg"],
            "git_plain": [],
            "scc_pkg": ["other"],
        },
        kept = {
            "hosted_own": ["scc_pkg"],
            "git_own": ["scc_pkg"],
            "path_own": ["scc_pkg"],
            "git_plain": [],
            "scc_pkg": ["other"],
        },
        sccs = struct(
            members = {"scc_pkg": "deps__scc__other__scc_pkg"},
        ),
    )
    labels = {
        "hosted_own": "@deps//:hosted_own",
        "git_own": "@deps//:git_own",
        "path_own": "@deps//:path_own",
        "git_plain": "@deps//:git_plain",
        "scc_pkg": "@deps//:scc_pkg",
    }
    hook_settings = {}

    emitted = {"hosted": {}, "git": {}, "path": {}}
    emit_hub_package_spokes(
        hub,
        plans,
        graph,
        labels,
        hook_settings,
        swiftpm_own,
        hosted_rule = lambda **kw: emitted["hosted"].update({kw["package_name"]: kw}),
        git_rule = lambda **kw: emitted["git"].update({kw["package_name"]: kw}),
        path_rule = lambda **kw: emitted["path"].update({kw["package_name"]: kw}),
        swiftpm_own_macos = swiftpm_own_macos,
    )

    asserts.equals(env, ["hosted_own"], sorted(emitted["hosted"].keys()))
    asserts.equals(env, ["git_own", "git_plain"], sorted(emitted["git"].keys()))
    asserts.equals(env, ["path_own"], sorted(emitted["path"].keys()))

    for kind, pkg in [("hosted", "hosted_own"), ("git", "git_own"), ("path", "path_own")]:
        attrs = emitted[kind][pkg]
        asserts.equals(env, swiftpm_own[pkg], attrs["swiftpm_own"], "%s:%s swiftpm_own" % (kind, pkg))
        asserts.equals(env, swiftpm_own_macos[pkg], attrs["swiftpm_own_macos"], "%s:%s swiftpm_own_macos" % (kind, pkg))
        asserts.equals(env, True, attrs["has_swiftpm_model"], "%s:%s has_swiftpm_model" % (kind, pkg))
        asserts.equals(env, True, attrs["has_swiftpm_model_macos"], "%s:%s has_swiftpm_model_macos" % (kind, pkg))
        asserts.equals(env, "@deps//:ios_native_deps.json", attrs["ios_native_deps"])
        asserts.equals(env, pub_tag.ios_plugin_deps[pkg], attrs["plugin_native_deps"])
        asserts.equals(env, pub_tag.ios_plugin_defines[pkg], attrs["plugin_defines"])
        asserts.equals(env, hub.windows_plugin_link_libs[pkg], attrs["windows_link_libs"])
        asserts.equals(env, True, attrs["has_windows_link_libs"])
        asserts.equals(env, {"scc_pkg": "deps__scc__other__scc_pkg"}, attrs["cycle_deps"])
        asserts.equals(env, "@deps//:pub_packages.json", attrs["hub_packages"])
        asserts.equals(env, "@deps//:desktop_libraries.bzl", attrs["desktop_libraries"])
        asserts.equals(env, ["//ext:BUILD.bazel"], attrs["overlay_roots"])
        asserts.equals(env, "//:Package.resolved", attrs["package_resolved"])
        asserts.equals(env, "@deps//:swift_package_sha256.json", attrs["package_sha256"])
        asserts.equals(env, "//:pubspec.lock", attrs["pubspec_lock"])

    git_own = emitted["git"]["git_own"]
    asserts.equals(env, "https://example.com/git_own.git", git_own["url"])
    asserts.equals(env, "0" * 40, git_own["resolved_ref"])
    asserts.equals(env, "packages/git_own", git_own["git_path"])

    git_plain = emitted["git"]["git_plain"]
    asserts.equals(env, "", git_plain["swiftpm_own"])
    asserts.equals(env, True, git_plain["has_swiftpm_model"])
    asserts.equals(env, [], git_plain["windows_link_libs"])
    asserts.equals(env, False, git_plain["has_windows_link_libs"])
    return unittest.end(env)

_spoke_attr_parity_test = unittest.make(_spoke_attr_parity_test_impl)

def flutter_pub_spokes_test_suite(name):
    """Defines unit tests for `flutter_pub_spokes.bzl`."""
    small_unittest_suite(
        name,
        _hub_swiftpm_own_test,
        _spoke_attr_parity_test,
    )
