"""Unit and analysis tests for `apple_privacy_bundles` and `flutter_plugin` privacy propagation."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("//flutter:defs.bzl", "flutter_plugin")
load("//flutter:providers.bzl", "FlutterInfo")
load(
    "//flutter/private:apple_privacy_bundles.bzl",
    "plan_privacy_manifest_bundles",
    "privacy_bundle_info_plist",
)

visibility(["//flutter/tests/..."])

def _fake_file(short_path, pkg = ""):
    return struct(
        short_path = short_path,
        owner = struct(package = pkg) if pkg else None,
    )

def _info_plist_bndl_test_impl(ctx):
    env = unittest.begin(ctx)
    plist = privacy_bundle_info_plist("url_launcher_ios_privacy")
    asserts.true(env, "<key>CFBundlePackageType</key>\n\t<string>BNDL</string>" in plist)
    asserts.true(env, "<key>CFBundleName</key>\n\t<string>url_launcher_ios_privacy</string>" in plist)
    asserts.true(env, "<key>CFBundleIdentifier</key>\n\t<string>org.cocoapods.url-launcher-ios-privacy</string>" in plist)
    asserts.false(env, "CFBundleExecutable" in plist, "resource bundle plist must not declare CFBundleExecutable")
    return unittest.end(env)

_info_plist_bndl_test = unittest.make(_info_plist_bndl_test_impl)

def _plan_default_and_named_bundles_test_impl(ctx):
    env = unittest.begin(ctx)
    f_default = _fake_file("ext/url_launcher_ios/Sources/Resources/PrivacyInfo.xcprivacy")
    f_named = _fake_file("ext/camera_avfoundation/Sources/Resources/PrivacyInfo.xcprivacy")
    app_info = struct(
        apple_privacy_bundles = depset([
            struct(package = "url_launcher_ios", bundle_name = "url_launcher_ios_privacy", file = f_default),
            struct(package = "camera_avfoundation", bundle_name = "camera_avfoundation_Privacy", file = f_named),
        ]),
        apple_privacy_manifests = depset([f_default, f_named]),
    )
    plan = plan_privacy_manifest_bundles(app_info, "fallback")
    asserts.equals(env, ["camera_avfoundation_Privacy.bundle", "url_launcher_ios_privacy.bundle"], [e.dir_name for e in plan])
    asserts.equals(env, [f_named, f_default], [e.file for e in plan])
    for entry in plan:
        asserts.true(env, "<string>BNDL</string>" in entry.info_plist)
        asserts.false(env, "CFBundleExecutable" in entry.info_plist)
    return unittest.end(env)

_plan_default_and_named_bundles_test = unittest.make(_plan_default_and_named_bundles_test_impl)

def _plan_two_manifests_and_vendored_test_impl(ctx):
    """Two manifests in one plugin or plugin + vendored framework manifest never collide."""
    env = unittest.begin(ctx)
    f_own = _fake_file("ext/my_plugin/ios/Resources/PrivacyInfo.xcprivacy")
    f_extra = _fake_file("ext/my_plugin/ios/Classes/PrivacyInfo.xcprivacy")
    f_vendored = _fake_file("ext/my_plugin/ios/Frameworks/VendorSDK.xcframework/PrivacyInfo.xcprivacy")
    app_info = struct(
        apple_privacy_bundles = depset([
            struct(package = "my_plugin", bundle_name = "my_plugin_privacy", file = f_own),
            struct(package = "my_plugin", bundle_name = "my_plugin_privacy", file = f_extra),
            struct(package = "my_plugin", bundle_name = "VendorSDK_privacy", file = f_vendored),
            # Exact duplicate File object should be emitted once.
            struct(package = "my_plugin", bundle_name = "my_plugin_privacy", file = f_own),
        ]),
        apple_privacy_manifests = depset([f_own, f_extra, f_vendored]),
    )
    plan = plan_privacy_manifest_bundles(app_info, "fallback")
    asserts.equals(
        env,
        [
            "VendorSDK_privacy.bundle",
            "my_plugin_privacy.bundle",
            "my_plugin_privacy_2.bundle",
        ],
        [e.dir_name for e in plan],
    )
    asserts.equals(env, [f_vendored, f_extra, f_own], [e.file for e in plan])
    return unittest.end(env)

_plan_two_manifests_and_vendored_test = unittest.make(_plan_two_manifests_and_vendored_test_impl)

def _plan_legacy_provider_fallback_test_impl(ctx):
    """Providers carrying only `apple_privacy_manifests` still receive `<pkg>_privacy.bundle` names."""
    env = unittest.begin(ctx)
    f_a = _fake_file("pkg_a/PrivacyInfo.xcprivacy", pkg = "third_party/pkg_a")
    f_b = _fake_file("pkg_b/PrivacyInfo.xcprivacy", pkg = "third_party/pkg_a")
    app_info = struct(
        apple_privacy_bundles = depset(),
        apple_privacy_manifests = depset([f_a, f_b]),
    )
    plan = plan_privacy_manifest_bundles(app_info, "app_privacy")
    asserts.equals(env, ["pkg_a_privacy.bundle", "pkg_a_privacy_2.bundle"], [e.dir_name for e in plan])
    return unittest.end(env)

_plan_legacy_provider_fallback_test = unittest.make(_plan_legacy_provider_fallback_test_impl)

def _flutter_plugin_privacy_bundles_test_impl(ctx):
    env = analysistest.begin(ctx)
    info = analysistest.target_under_test(env)[FlutterInfo]
    bundles = sorted(
        [(e.package, e.bundle_name, e.file.basename) for e in info.apple_privacy_bundles.to_list()],
    )
    asserts.equals(
        env,
        [
            ("sample_privacy_plugin", "CustomPodPrivacy", "PrivacyInfo.xcprivacy"),
            ("sample_privacy_plugin", "sample_privacy_plugin_privacy", "PrivacyInfo.xcprivacy"),
        ],
        bundles,
    )
    return analysistest.end(env)

_flutter_plugin_privacy_bundles_test = analysistest.make(_flutter_plugin_privacy_bundles_test_impl)

def apple_privacy_bundles_test_suite(name):
    """Declares unit and analysis tests for Apple plugin privacy manifest bundles.

    Args:
        name: Name prefix for the declared test suite targets.
    """
    unittest.suite(
        name + "_unit",
        _info_plist_bndl_test,
        _plan_default_and_named_bundles_test,
        _plan_two_manifests_and_vendored_test,
        _plan_legacy_provider_fallback_test,
    )

    m_named = name + "_named/PrivacyInfo.xcprivacy"
    m_default = name + "_default/PrivacyInfo.xcprivacy"
    write_file(
        name = name + "_named_manifest",
        out = m_named,
        content = ["<plist/>"],
        tags = ["manual"],
    )
    write_file(
        name = name + "_default_manifest",
        out = m_default,
        content = ["<plist/>"],
        tags = ["manual"],
    )
    flutter_plugin(
        name = name + "_plugin",
        package_name = "sample_privacy_plugin",
        apple_privacy_files = [
            ":" + m_named,
            ":" + m_default,
        ],
        apple_privacy_bundles = {
            m_named: "CustomPodPrivacy",
        },
        tags = ["manual"],
    )
    _flutter_plugin_privacy_bundles_test(
        name = name + "_plugin_provider",
        target_under_test = ":" + name + "_plugin",
    )

    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_unit",
            ":" + name + "_plugin_provider",
        ],
    )
