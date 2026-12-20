"""Unit and analysis tests for static CocoaPods .podspec reading and wiring (POD-12)."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load("//flutter:ios.bzl", "flutter_apple_plugin_library")
load(
    "//flutter/private:flutter_pub_apple.bzl",
    "apple_plugin_targets",
    "detect_apple_plugin_sources",
    "plugin_privacy_files_arg",
)
load(
    "//flutter/private:flutter_pub_apple_local.bzl",
    "apply_apple_native_deps",
)
load(
    "//flutter/private:flutter_pub_package.bzl",
    "make_flutter_plugin_build_content",
)
load(
    "//flutter/private:podspec_read.bzl",
    "detect_apple_podspecs",
    "podspec_unsupported_field_error",
    "read_plugin_podspec",
    "resolve_podspec_privacy_path",
    "splice_apple_podspec_link_settings",
    "with_apple_podspecs",
)
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

_WEBRTC_PODSPEC = """\
Pod::Spec.new do |s|
  s.name             = 'flutter_webrtc'
  s.version          = '0.9.24'
  s.summary          = 'Flutter WebRTC plugin to do real-time media'
  s.homepage         = 'https://github.com/flutter-webrtc/flutter-webrtc'
  s.license          = { :file => '../LICENSE' }
  s.author           = { 'CloudWebRtc' => 'danieldafen@live.com' }
  s.source           = { :path => '.' }
  s.source_files     = 'Classes/**/*'
  s.public_header_files = 'Classes/**/*.h'
  s.platform         = :ios, '11.0'
  s.libraries        = 'c++', 'libsqlite3'
  s.frameworks       = ['AVFoundation', 'AudioToolbox']
  s.weak_frameworks  = 'MetricKit'
end
"""

_INAPPWEBVIEW_PODSPEC = """\
#
# To learn more about a Podspec see http://guides.cocoapods.org/syntax/podspec.html.
# Run `pod lib lint flutter_inappwebview_ios.podspec` to validate before publishing.
#
#
Pod::Spec.new do |s|
  s.name             = 'flutter_inappwebview_ios'
  s.version          = '1.1.2'
  s.summary          = 'A Flutter plugin for iOS'
  s.description      = <<-DESC
A Flutter plugin that allows you to add an inline webview and open an in-app browser window.
                       DESC
  s.homepage         = 'https://github.com/pichillilorenzo/flutter_inappwebview'
  s.license          = { :type => 'Apache 2.0', :file => '../LICENSE' }
  s.author           = { 'Lorenzo Pichilli' => 'profile.pichillilorenzo@gmail.com' }
  s.source           = { :http => 'https://example.com/flutter_inappwebview_ios-1.1.2.zip' }
  s.resources = 'Storyboards/**/*.storyboard'
  s.resource_bundles = {
    'flutter_inappwebview_ios_privacy' => ['Resources/PrivacyInfo.xcprivacy']
  }
  s.libraries = 'swiftCoreGraphics'
end
"""

_VALUE_FORMS_PODSPEC = """\
=begin
Block comment with end and s.vendored_frameworks = 'Ignored.xcframework'
=end
Pod::Spec.new do |spec|
  spec.description = <<~'EOF'
    end
    spec.resources = 'Ignored/**/*.png'
  EOF
  spec.framework = "AVFoundation"
  spec.frameworks += %w[CoreMedia AudioToolbox]
  spec.frameworks = %w(
    CoreVideo
    Metal
  )
  spec.ios.frameworks = [
    'Security', # inline comment
    "Vision",
  ]
  spec.weak_framework = %q[MetricKit]
  spec.weak_frameworks = %W[CoreHaptics LinkPresentation]
  spec.library = %Q[c++]
  spec.libraries = %w{libz sqlite3}
  spec.libraries = 'resolv', 'libxml2'
  spec.weak_frameworks = 'ARKit' if ENV['ARKIT']
  spec.resource = './Direct/PrivacyInfo.xcprivacy'
  spec.resources = []
  spec.resource_bundles = {}
  spec.resource_bundles = {
    'p1' => ['Resources/PrivacyInfo.xcprivacy'],
    "#{spec.module_name}_Privacy" => "Extra/PrivacyInfo.xcprivacy",
    'p2' => %w[Sub/PrivacyInfo.xcprivacy],
  }
end
"""

_SCOPING_PODSPEC = """\
Pod::Spec.new do |s|
  s.name = 'scoping_test'
  s.frameworks = 'AVFoundation'
  s.test_spec 'Tests' do |test_spec| test_spec.resources = 'Fixtures/*' end
  s.test_spec 'MoreTests' do |ts|
    ts.vendored_frameworks = 'Tests/Mock.framework'
    ts.frameworks = 'XCTest'
  end
  s.ios.app_spec 'App' do |app_spec|
    app_spec.resources = 'App/Resources/**/*.png'
    app_spec.vendored_libraries = 'App/libmock.a'
  end
  s.test_spec('Brace') { |ts| ts.resources = 'Brace/*' }
  s.subspec 'Core' do |ss| ss.frameworks = 'CoreLocation' end
  s.osx.subspec 'MacOnly' do |ms|
    ms.vendored_frameworks = 'Mac.xcframework'
  end
  if ENV['BT']
    s.frameworks = 'CoreBluetooth'
  elsif ENV['LOC']
    s.frameworks = 'CoreMotion'
  else
    s.frameworks = 'CoreTelephony'
  end
end
"""

_PLATFORM_PODSPEC = """\
Pod::Spec.new do |s|
  s.name = 'platform_test'
  s.frameworks = 'SharedFramework'
  s.ios.frameworks = 'UIKit'
  s.osx.frameworks = 'AppKit'
  s.macos.weak_frameworks = 'MetricKit'
  s.tvos.vendored_frameworks = 'TVOnly.xcframework'
end
"""

_DEPENDENCY_PODSPEC = """\
Pod::Spec.new do |s|
  s.name = 'google_maps_flutter_ios'
  s.dependency 'Flutter'
  s.dependency 'FlutterMacOS'
  s.dependency 'google_maps_flutter_ios/Core'
  s.dependency 'GoogleMaps', '>= 8.4', '< 11.0'
  s.dependency("Google-Maps-iOS-Utils", "~> 5.0")
  s.ios.dependency 'IosOnlyPod',
                   '~> 1.0'
  s.osx.dependency 'MacOnlyPod'
  s.dependency 'ConditionalPod' if ENV['COND']
  s.dependency('ParenCondPod') if cond('x')
  s.dependency('ParenUnlessPod', '~> 2.0') unless ENV['SKIP']
  s.dependency ('ParenCommaPod'), '~> 1.0'
  s.dependency ('ParenMultiConstraintPod'), '>= 1.0', '< 2.0' if ENV['COND']
  s.ios.dependency ('IosParenCommaPod'), '~> 1.0'
  s.dependency "#{s.name}/DynamicSubspec"
  s.subspec 'Maps' do |ss|
    ss.dependency 'SubspecPod'
    ss.dependency 'GoogleMaps'
  end
  s.test_spec 'Tests' do |ts|
    ts.dependency 'OCMock'
  end
  s.ios.app_spec 'App' do |aspect|
    aspect.dependency 'AppSpecPod'
  end
end
"""

def _make_mock_repo_ctx(files, dirs = None):
    """Build a mock repository `ctx` supporting both `readdir` and file-map lookups."""
    dirs_map = dirs if dirs != None else {}

    def _path(rel):
        """Return a mock path node for `rel`."""
        p = str(rel)
        is_dir = p in dirs_map
        base = p.rpartition("/")[2] if "/" in p else p
        if dirs != None:
            return struct(
                exists = (p in files) or is_dir,
                is_dir = is_dir,
                basename = base,
                readdir = lambda: [
                    struct(
                        basename = c.rpartition("/")[2] if "/" in c else c,
                        is_dir = c in dirs_map,
                    )
                    for c in dirs_map.get(p, [])
                ],
            )
        return struct(exists = p in files, basename = base)

    def _read(rel):
        """Read `rel` from `files`."""
        return files[str(rel)]

    return struct(
        attr = struct(
            hub_name = "deps",
            ios_native_deps = None,
            lock_packages = [],
            package_resolved = None,
            package_sha256 = None,
            plugin_native_deps = None,
            pubspec_lock = None,
        ),
        path = _path,
        read = _read,
    )

def _webrtc_and_normalization_test_impl(ctx):
    """Verify `flutter_webrtc` podspec shape and `lib` prefix normalization."""
    env = unittest.begin(ctx)
    res = read_plugin_podspec(_WEBRTC_PODSPEC, "ios/flutter_webrtc.podspec", "flutter_webrtc", "ios")
    asserts.equals(env, ["AVFoundation", "AudioToolbox"], res.frameworks)
    asserts.equals(env, ["MetricKit"], res.weak_frameworks)
    asserts.equals(env, ["c++", "sqlite3"], res.libraries)
    asserts.equals(env, [], res.privacy_manifests)

    norm_spec = """\
Pod::Spec.new do |s|
  s.libraries = ['libz', 'z', 'c++', 'sqlite3', 'libsqlite3', 'resolv', 'swiftCoreGraphics', 'lib', 'libz']
end
"""
    norm = read_plugin_podspec(norm_spec, "ios/norm.podspec", "norm", "ios")
    asserts.equals(env, ["z", "c++", "sqlite3", "resolv", "swiftCoreGraphics", "lib"], norm.libraries)
    return unittest.end(env)

_webrtc_and_normalization_test = unittest.make(_webrtc_and_normalization_test_impl)

def _all_value_forms_test_impl(ctx):
    """Verify every accepted string, array, `%w[...]`, `%q[...]`, `+=`, modifier, and hash form."""
    env = unittest.begin(ctx)
    res = read_plugin_podspec(_VALUE_FORMS_PODSPEC, "ios/forms.podspec", "forms", "ios")
    asserts.equals(
        env,
        ["AVFoundation", "CoreMedia", "AudioToolbox", "CoreVideo", "Metal", "Security", "Vision"],
        res.frameworks,
    )
    asserts.equals(env, ["MetricKit", "CoreHaptics", "LinkPresentation", "ARKit"], res.weak_frameworks)
    asserts.equals(env, ["c++", "z", "sqlite3", "resolv", "xml2"], res.libraries)
    asserts.equals(
        env,
        [
            "./Direct/PrivacyInfo.xcprivacy",
            "Resources/PrivacyInfo.xcprivacy",
            "Extra/PrivacyInfo.xcprivacy",
            "Sub/PrivacyInfo.xcprivacy",
        ],
        res.privacy_manifests,
    )
    asserts.equals(
        env,
        "ios/Direct/PrivacyInfo.xcprivacy",
        resolve_podspec_privacy_path("ios", "./Direct/PrivacyInfo.xcprivacy", "forms", "ios/forms.podspec"),
    )
    return unittest.end(env)

_all_value_forms_test = unittest.make(_all_value_forms_test_impl)

def _scoping_and_platforms_test_impl(ctx):
    """Verify single-line and multi-line `test_spec`/`app_spec` skipping, unioning, and platform scopes."""
    env = unittest.begin(ctx)
    res = read_plugin_podspec(_SCOPING_PODSPEC, "ios/scoping_test.podspec", "scoping_test", "ios")
    asserts.equals(
        env,
        ["AVFoundation", "CoreLocation", "CoreBluetooth", "CoreMotion", "CoreTelephony"],
        res.frameworks,
    )

    ios_res = read_plugin_podspec(_PLATFORM_PODSPEC, "ios/platform_test.podspec", "platform_test", "ios")
    asserts.equals(env, ["SharedFramework", "UIKit"], ios_res.frameworks)
    asserts.equals(env, [], ios_res.weak_frameworks)

    macos_res = read_plugin_podspec(_PLATFORM_PODSPEC, "macos/platform_test.podspec", "platform_test", "macos")
    asserts.equals(env, ["SharedFramework", "AppKit"], macos_res.frameworks)
    asserts.equals(env, ["MetricKit"], macos_res.weak_frameworks)
    return unittest.end(env)

_scoping_and_platforms_test = unittest.make(_scoping_and_platforms_test_impl)

def _legacy_privacy_and_darwin_discovery_test_impl(ctx):
    """Verify legacy `ios/Resources/PrivacyInfo.xcprivacy` merging, missing-path skip, and `darwin/` discovery."""
    env = unittest.begin(ctx)
    podspec_text = """\
Pod::Spec.new do |s|
  s.frameworks = %w[AVFoundation]
  s.weak_frameworks = 'MetricKit'
  s.libraries = 'c++'
  s.resource_bundles = {
    'legacy_privacy' => ['Resources/PrivacyInfo.xcprivacy'],
    "#{s.module_name}_Privacy" => 'Stale/PrivacyInfo.xcprivacy'
  }
end
"""
    files = {
        "ios/Classes/LegacyPlugin.swift": "import Flutter\n",
        "ios/legacy_pkg.podspec": podspec_text,
        "ios/Resources/PrivacyInfo.xcprivacy": "<plist/>",
    }
    dirs = {
        "ios": ["ios/Classes", "ios/Resources", "ios/legacy_pkg.podspec"],
        "ios/Classes": ["ios/Classes/LegacyPlugin.swift"],
        "ios/Resources": ["ios/Resources/PrivacyInfo.xcprivacy"],
    }
    mock_ctx = _make_mock_repo_ctx(files, dirs = dirs)
    plugin_block = struct(platforms = {"ios": {"pluginClass": "LegacyPlugin"}})
    detected = detect_apple_plugin_sources(mock_ctx, "legacy_pkg", plugin_block)
    asserts.equals(env, ["ios/Resources/PrivacyInfo.xcprivacy"], detected.ios_manifests)
    asserts.equals(env, {"ios/Resources/PrivacyInfo.xcprivacy": "legacy_privacy"}, detected.ios_privacy_bundles)
    asserts.equals(env, ["AVFoundation"], detected.ios_podspec.frameworks)

    # Stub ctx without `.readdir` still discovers `<dir>/<plugin>.podspec` and merges manifests.
    stub_ctx = _make_mock_repo_ctx(files, dirs = None)
    stub_pods = detect_apple_podspecs(stub_ctx, "legacy_pkg", [], ["ios/Classes"], False, False)
    asserts.equals(env, ["ios/Resources/PrivacyInfo.xcprivacy"], stub_pods.ios_manifests)

    # Shared `darwin/` podspec discovery when `ios/` has no `.podspec`.
    darwin_files = {
        "darwin/shared_pkg.podspec": "Pod::Spec.new do |s|\n  s.resources = 'Resources/PrivacyInfo.xcprivacy'\nend\n",
        "darwin/Resources/PrivacyInfo.xcprivacy": "<plist/>",
    }
    darwin_ctx = _make_mock_repo_ctx(darwin_files, dirs = None)
    darwin_pods = detect_apple_podspecs(darwin_ctx, "shared_pkg", [], ["ios/Classes"], False, False)
    asserts.equals(env, ["darwin/Resources/PrivacyInfo.xcprivacy"], darwin_pods.ios_manifests)

    # Rendered spoke BUILD wires sdk_frameworks, weak_sdk_frameworks, and sdk_dylibs; empty omits all three.
    base_targets = apple_plugin_targets("legacy_pkg", ["ios/Classes"], [], "ios")
    wired = apply_apple_native_deps(mock_ctx, "legacy_pkg", detected, base_targets)
    asserts.true(env, 'sdk_frameworks = ["AVFoundation"],' in wired)
    asserts.true(env, 'weak_sdk_frameworks = ["MetricKit"],' in wired)
    asserts.true(env, 'sdk_dylibs = ["c++"],' in wired)

    empty_apple = struct(ios_podspec = None, macos_podspec = None)
    unchanged = splice_apple_podspec_link_settings(base_targets, "legacy_pkg", empty_apple)
    asserts.equals(env, base_targets, unchanged)
    return unittest.end(env)

_legacy_privacy_and_darwin_discovery_test = unittest.make(_legacy_privacy_and_darwin_discovery_test_impl)

def _refusal_is_per_platform_test_impl(ctx):
    """A podspec the reader refuses refuses its platform's libraries, not the fetch, and not the other platform."""
    env = unittest.begin(ctx)
    refused = read_plugin_podspec(_INAPPWEBVIEW_PODSPEC, "ios/flutter_inappwebview_ios.podspec", "flutter_inappwebview_ios", "ios")
    asserts.true(env, "declares resources ('Storyboards/**/*.storyboard')" in refused.error, refused.error)
    asserts.equals(env, [], refused.frameworks + refused.libraries + refused.privacy_manifests + refused.defines)
    asserts.equals(env, None, read_plugin_podspec(_WEBRTC_PODSPEC, "ios/flutter_webrtc.podspec", "flutter_webrtc", "ios").error)
    unclosed = read_plugin_podspec("Pod::Spec.new do |s|\n  s.frameworks = ['A'\nend\n", "ios/u.podspec", "u", "ios")
    asserts.true(env, "is not closed before the end of the file" in unclosed.error, unclosed.error)

    # A plugin with both Apple sides whose iOS podspec is refused: only the iOS side.
    files = {
        "ios/Classes/Plugin.swift": "import Flutter\n",
        "ios/both.podspec": "Pod::Spec.new do |s|\n  s.vendored_frameworks = 'Foo.xcframework'\nend\n",
        "macos/Classes/Plugin.swift": "import FlutterMacOS\n",
        "macos/both.podspec": "Pod::Spec.new do |s|\n  s.frameworks = 'AppKit'\nend\n",
    }
    dirs = {
        "ios": ["ios/Classes", "ios/both.podspec"],
        "ios/Classes": ["ios/Classes/Plugin.swift"],
        "macos": ["macos/Classes", "macos/both.podspec"],
        "macos/Classes": ["macos/Classes/Plugin.swift"],
    }
    mock = _make_mock_repo_ctx(files, dirs = dirs)
    plugin_block = struct(platforms = {"ios": {"pluginClass": "P"}, "macos": {"pluginClass": "P"}})
    detected = detect_apple_plugin_sources(mock, "both", plugin_block)
    asserts.equals(env, None, detected.ios_podspec)
    asserts.true(env, "declares vendored_frameworks ('Foo.xcframework')" in detected.ios_podspec_error, detected.ios_podspec_error)
    asserts.equals(env, None, detected.macos_podspec_error)
    asserts.equals(env, ["AppKit"], detected.macos_podspec.frameworks)

    written = {}
    mock_with_file = struct(attr = mock.attr, path = mock.path, read = mock.read, file = lambda path, content: written.update({path: content}))
    base = apple_plugin_targets("both", ["ios/Classes"], [], "ios") + apple_plugin_targets("both", ["macos/Classes"], [], "macos")
    wired = apply_apple_native_deps(mock_with_file, "both", detected, base)
    asserts.true(env, 'name = "both_apple_ios_unbuildable"' in wired, wired)
    asserts.true(env, '":both_apple_ios_unbuildable",' in wired, wired)
    asserts.true(env, "its ios side cannot be built" in wired, wired)
    asserts.false(env, "both_apple_macos_unbuildable" in wired, wired)
    asserts.true(env, 'sdk_frameworks = ["AppKit"],' in wired, wired)
    asserts.equals(env, ["apple_unbuildable.bzl"], written.keys())
    return unittest.end(env)

_refusal_is_per_platform_test = unittest.make(_refusal_is_per_platform_test_impl)

def _error_message_wording_test_impl(ctx):
    """Verify exact Message 5 wording."""
    env = unittest.begin(ctx)
    msg = podspec_unsupported_field_error(
        "flutter_inappwebview_ios",
        "ios/flutter_inappwebview_ios.podspec",
        17,
        "resources",
        "'Storyboards/**/*.storyboard'",
    )
    expected = (
        'Flutter plugin "flutter_inappwebview_ios": ios/flutter_inappwebview_ios.podspec:17 ' +
        "declares resources ('Storyboards/**/*.storyboard'), which rules_flutter does not build for plugins. " +
        "Replace the plugin's BUILD file with an overlay (flutter.plugin_overlays)."
    )
    asserts.equals(env, expected, msg)
    return unittest.end(env)

_error_message_wording_test = unittest.make(_error_message_wording_test_impl)

def _pod_dependencies_test_impl(ctx):
    """Verify `s.dependency` extraction: platform scoping, subspecs, parens, Flutter/self filtering."""
    env = unittest.begin(ctx)
    ios_res = read_plugin_podspec(_DEPENDENCY_PODSPEC, "ios/google_maps_flutter_ios.podspec", "google_maps_flutter_ios", "ios")
    asserts.equals(env, None, ios_res.error)
    asserts.equals(
        env,
        [
            "GoogleMaps",
            "Google-Maps-iOS-Utils",
            "IosOnlyPod",
            "ConditionalPod",
            "ParenCondPod",
            "ParenUnlessPod",
            "ParenCommaPod",
            "ParenMultiConstraintPod",
            "IosParenCommaPod",
            "SubspecPod",
        ],
        ios_res.dependencies,
    )

    macos_res = read_plugin_podspec(_DEPENDENCY_PODSPEC, "macos/google_maps_flutter_ios.podspec", "google_maps_flutter_ios", "macos")
    asserts.equals(env, None, macos_res.error)
    asserts.equals(
        env,
        [
            "GoogleMaps",
            "Google-Maps-iOS-Utils",
            "MacOnlyPod",
            "ConditionalPod",
            "ParenCondPod",
            "ParenUnlessPod",
            "ParenCommaPod",
            "ParenMultiConstraintPod",
            "SubspecPod",
        ],
        macos_res.dependencies,
    )

    bad_paren_deps = read_plugin_podspec(
        "Pod::Spec.new do |s|\n  s.dependency ('Bad', '~> 1.0'), '~> 2.0'\n  s.dependency ('Plus') + 'x'\n  s.dependency ('Dangling'),\nend\n",
        "ios/bad_paren.podspec",
        "bad_paren",
        "ios",
    )
    asserts.equals(env, None, bad_paren_deps.error)
    asserts.equals(env, [], bad_paren_deps.dependencies)

    flutter_only = read_plugin_podspec(
        "Pod::Spec.new do |s|\n  s.name = 'plain_plugin'\n  s.dependency 'Flutter'\nend\n",
        "ios/plain_plugin.podspec",
        "plain_plugin",
        "ios",
    )
    asserts.equals(env, None, flutter_only.error)
    asserts.equals(env, [], flutter_only.dependencies)

    # `ss.name` inside `s.subspec` must not overwrite root `pod_name` (self-subspec filtering).
    subspec_named = read_plugin_podspec(
        """\
Pod::Spec.new do |s|
  s.name = 'ActualPod'
  s.dependency 'Flutter'
  s.dependency 'ActualPod/Core'
  s.subspec 'Core' do |ss|
    ss.name = 'Core'
    ss.dependency 'ActualPod/Other'
  end
  s.subspec 'Other' do |so|
    so.name = 'Other'
    so.dependency 'ExternalPod', '~> 1.0'
  end
end
""",
        "ios/wrapper_plugin.podspec",
        "wrapper_plugin",
        "ios",
    )
    asserts.equals(env, None, subspec_named.error)
    asserts.equals(env, ["ExternalPod"], subspec_named.dependencies)
    return unittest.end(env)

_pod_dependencies_test = unittest.make(_pod_dependencies_test_impl)

def _unscoped_subspec_platform_test_impl(ctx):
    """Verify unscoped `s.subspec` blocks setting `ss.platform` / `ss.platforms` skip inactive platforms."""
    env = unittest.begin(ctx)
    podspec = """\
Pod::Spec.new do |s|
  s.name = 'darwin_plugin'
  s.frameworks = 'Foundation'
  s.subspec 'macOS' do |ss|
    ss.platform = :osx, '10.15'
    ss.frameworks = 'AppKit'
    ss.vendored_frameworks = 'Mac.xcframework'
    ss.dependency 'MacSubspecPod'
    ss.subspec 'MacNested' do |ns|
      ns.dependency 'MacNestedPod'
    end
    if ENV['EXTRA']
      ss.dependency 'MacExtraPod'
    end
  end
  s.subspec('BraceMac') { |ms| ms.platform = :osx; ms.vendored_frameworks = 'BraceMac.xcframework'; ms.dependency 'BraceMacPod' }
  s.subspec 'iOS' do |ss|
    ss.platform = :ios, '12.0'
    ss.frameworks = 'UIKit'
    ss.dependency 'IosSubspecPod'
  end
  s.subspec 'MultiPlat' do |ss|
    ss.platforms = { :ios => '12.0', :osx => '10.15' }
    ss.dependency 'SharedSubspecPod'
  end
  s.subspec 'TvOnly' do |ss|
    ss.platforms = [:tvos]
    ss.vendored_frameworks = 'TV.xcframework'
    ss.dependency 'TvPod'
  end
end
"""
    ios_res = read_plugin_podspec(podspec, "darwin/darwin_plugin.podspec", "darwin_plugin", "ios")
    asserts.equals(env, None, ios_res.error)
    asserts.equals(env, ["Foundation", "UIKit"], ios_res.frameworks)
    asserts.equals(env, ["IosSubspecPod", "SharedSubspecPod"], ios_res.dependencies)

    macos_res = read_plugin_podspec(podspec, "darwin/darwin_plugin.podspec", "darwin_plugin", "macos")
    asserts.true(env, "declares vendored_frameworks ('Mac.xcframework')" in macos_res.error, macos_res.error)

    macos_ok_spec = podspec.replace("    ss.vendored_frameworks = 'Mac.xcframework'\n", "").replace(" ms.vendored_frameworks = 'BraceMac.xcframework';", "")
    macos_ok = read_plugin_podspec(macos_ok_spec, "darwin/darwin_plugin.podspec", "darwin_plugin", "macos")
    asserts.equals(env, None, macos_ok.error)
    asserts.equals(env, ["Foundation", "AppKit"], macos_ok.frameworks)
    asserts.equals(
        env,
        ["MacSubspecPod", "MacNestedPod", "MacExtraPod", "BraceMacPod", "SharedSubspecPod"],
        macos_ok.dependencies,
    )
    return unittest.end(env)

_unscoped_subspec_platform_test = unittest.make(_unscoped_subspec_platform_test_impl)

def _statement_order_and_toplevel_platform_test_impl(ctx):
    """Verify `platform` / `platforms` gates prior statements in unscoped subspecs and top-level specs."""
    env = unittest.begin(ctx)
    ordered_subspec = """\
Pod::Spec.new do |s|
  s.name = 'ordered_subspec'
  s.frameworks = 'Foundation'
  s.subspec 'macOS' do |ss|
    ss.frameworks = 'AppKit'
    ss.vendored_frameworks = 'MacLate.xcframework'
    ss.resources = 'MacAssets.bundle'
    ss.dependency 'MacLatePod'
    ss.subspec 'Nested' do |ns|
      ns.dependency 'MacLateNestedPod'
    end
    ss.platform = :osx, '10.15'
  end
  s.subspec 'MacHash' do |ss|
    ss.dependency 'MacHashPod'
    ss.vendored_frameworks = 'MacHash.xcframework'
    ss.platforms = { :osx => '10.15' }
  end
  s.subspec 'iOS' do |ss|
    ss.dependency 'IosEarlyPod'
    ss.platform = :ios, '12.0'
  end
end
"""
    ios_res = read_plugin_podspec(ordered_subspec, "darwin/ordered_subspec.podspec", "ordered_subspec", "ios")
    asserts.equals(env, None, ios_res.error)
    asserts.equals(env, ["Foundation"], ios_res.frameworks)
    asserts.equals(env, ["IosEarlyPod"], ios_res.dependencies)

    mac_refusal = read_plugin_podspec(ordered_subspec, "darwin/ordered_subspec.podspec", "ordered_subspec", "macos")
    asserts.true(env, "vendored_frameworks" in mac_refusal.error, mac_refusal.error)

    toplevel_mac_only = """\
Pod::Spec.new do |s|
  s.name = 'mac_only'
  s.frameworks = 'AppKit'
  s.vendored_frameworks = 'MacTop.xcframework'
  s.resources = 'MacTop.bundle'
  s.dependency 'MacTopPod'
  s.platform = :osx, '10.15'
end
"""
    ios_top = read_plugin_podspec(toplevel_mac_only, "darwin/mac_only.podspec", "mac_only", "ios")
    asserts.equals(env, None, ios_top.error)
    asserts.equals(env, [], ios_top.frameworks)
    asserts.equals(env, [], ios_top.dependencies)

    mac_top = read_plugin_podspec(toplevel_mac_only, "darwin/mac_only.podspec", "mac_only", "macos")
    asserts.true(env, "vendored_frameworks" in mac_top.error, mac_top.error)
    return unittest.end(env)

_statement_order_and_toplevel_platform_test = unittest.make(_statement_order_and_toplevel_platform_test_impl)

def _plugin_macro_surface_test_impl(ctx):
    """Verify pure-Swift and ObjC SDK `linkopts` on `flutter_apple_plugin_library`."""
    env = unittest.begin(ctx)
    asserts.equals(
        env,
        ["-ObjC", "-framework", "AVFoundation", "-weak_framework", "MetricKit", "-lc++"],
        ctx.attr.swift_linkopts,
    )
    asserts.equals(
        env,
        ["-framework", "AVFoundation", "-weak_framework", "MetricKit", "-lsqlite3"],
        ctx.attr.objc_linkopts,
    )
    return unittest.end(env)

_plugin_macro_surface_test = unittest.make(
    _plugin_macro_surface_test_impl,
    attrs = {
        "objc_linkopts": attr.string_list(mandatory = True),
        "swift_linkopts": attr.string_list(mandatory = True),
    },
)

def _podspec_failure_probe_impl(ctx):
    """Fail analysis with the refusal podspec parsing, the multiple-podspec scan, or spoke dep wiring returns.

    The reader returns a refusal instead of failing the fetch; the probe
    raises it, so that `analysistest` checks its words. In `before_deps` mode
    the probe raises the spoke BUILD content when it refuses the iOS side, so
    the checks see that side's refusal there.
    """
    mode = ctx.attr.mode
    if mode == "parse":
        res = read_plugin_podspec(ctx.attr.text, ctx.attr.path, ctx.attr.plugin, ctx.attr.platform)
        if res.error:
            fail(res.error)
    elif mode == "multi":
        mock_ctx = _make_mock_repo_ctx(
            {"ios/zeta.podspec": "", "ios/alpha.podspec": ""},
            dirs = {"ios": ["ios/zeta.podspec", "ios/alpha.podspec"]},
        )
        detected = detect_apple_podspecs(mock_ctx, ctx.attr.plugin, [], ["ios/Classes"], False, False)
        if detected.ios_error:
            fail(detected.ios_error)
    elif mode == "before_deps":
        mock_ctx = _make_mock_repo_ctx({"ios/flutter_inappwebview_ios.podspec": _INAPPWEBVIEW_PODSPEC})
        mock_with_bad_pod = struct(
            attr = struct(
                hub_name = "deps",
                ios_native_deps = "//:missing.json",
                lock_packages = [],
                package_resolved = None,
                package_sha256 = None,
                plugin_native_deps = '{"flutter_inappwebview_ios": ["//override:target"]}',
                pubspec_lock = None,
            ),
            path = mock_ctx.path,
            read = mock_ctx.read,
            file = lambda _path, _content: None,
        )
        build_txt = apple_plugin_targets("flutter_inappwebview_ios", ["ios/Classes"], [], "ios")
        content = apply_apple_native_deps(
            mock_with_bad_pod,
            "flutter_inappwebview_ios",
            struct(macos_srcs = [], ios_srcs = ["ios/Classes"]),
            build_txt,
        )
        if "_apple_ios_unbuildable" in content:
            fail(content)
    return [DefaultInfo(files = depset())]

_podspec_failure_probe = rule(
    implementation = _podspec_failure_probe_impl,
    attrs = {
        "mode": attr.string(default = "parse"),
        "path": attr.string(default = "ios/probe.podspec"),
        "platform": attr.string(default = "ios"),
        "plugin": attr.string(mandatory = True),
        "text": attr.string(default = ""),
    },
)

def _expect_failure_test_impl(ctx):
    """Assert that target analysis failed with every expected substring."""
    env = analysistest.begin(ctx)
    for exp in ctx.attr.expected_messages:
        asserts.expect_failure(env, exp)
    return analysistest.end(env)

_expect_failure_test = analysistest.make(
    _expect_failure_test_impl,
    expect_failure = True,
    attrs = {
        "expected_messages": attr.string_list(mandatory = True),
    },
)

podspec_failure_probe = _podspec_failure_probe
podspec_expect_failure_test = _expect_failure_test

def _pure_swift_ccinfo_test_impl(ctx):
    """Assert that a pure-Swift `flutter_apple_plugin_library` propagates SDK link flags in `CcInfo`."""
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    flags = [
        flag
        for li in tut[CcInfo].linking_context.linker_inputs.to_list()
        for flag in li.user_link_flags
    ]
    for expected_flag in ("-framework", "AVFoundation", "-weak_framework", "MetricKit", "-lc++"):
        asserts.true(
            env,
            expected_flag in flags,
            "Expected %s in CcInfo user_link_flags, got %s" % (expected_flag, flags),
        )
    return analysistest.end(env)

_pure_swift_ccinfo_test = analysistest.make(
    _pure_swift_ccinfo_test_impl,
    config_settings = {
        "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:macos_arm64"))],
        "//command_line_option:platforms": str(Label("//flutter/platforms:ios_arm64")),
        "//command_line_option:xcode_version_config": str(Label("//flutter/tests:ios_test_fake_xcode_config")),
        str(Label("//flutter:profile")): False,
    },
)

def _fail_case(suffix, plugin, text, expected, mode = "parse", path = ""):
    """Build one negative podspec test case struct."""
    spec_path = path if path else ("ios/%s.podspec" % plugin)
    return struct(suffix = suffix, mode = mode, plugin = plugin, path = spec_path, text = text, expected = expected)

_MSG5_TAIL = (
    ", which rules_flutter does not build for plugins. " +
    "Replace the plugin's BUILD file with an overlay (flutter.plugin_overlays)."
)

_FAILURE_CASES = [
    _fail_case(
        "inappwebview",
        "flutter_inappwebview_ios",
        _INAPPWEBVIEW_PODSPEC,
        [
            'Flutter plugin "flutter_inappwebview_ios": ios/flutter_inappwebview_ios.podspec:17 ' +
            "declares resources ('Storyboards/**/*.storyboard')" + _MSG5_TAIL,
        ],
    ),
    _fail_case(
        "vendored_fw",
        "vendored_fw",
        "Pod::Spec.new do |s|\n  s.name = 'vendored_fw'\n  s.vendored_frameworks = 'Frameworks/Foo.xcframework'\nend\n",
        [
            'Flutter plugin "vendored_fw": ios/vendored_fw.podspec:3 ' +
            "declares vendored_frameworks ('Frameworks/Foo.xcframework')" + _MSG5_TAIL,
        ],
    ),
    _fail_case(
        "vendored_lib",
        "vendored_lib",
        "Pod::Spec.new do |s|\n  s.name = 'vendored_lib'\n  s.vendored_libraries = 'Libraries/libfoo.a'\nend\n",
        [
            'Flutter plugin "vendored_lib": ios/vendored_lib.podspec:3 ' +
            "declares vendored_libraries ('Libraries/libfoo.a')" + _MSG5_TAIL,
        ],
    ),
    _fail_case(
        "bad_bundles",
        "bad_bundles",
        "Pod::Spec.new do |s|\n  s.name = 'bad_bundles'\n  s.resource_bundles = {'Assets' => ['Assets/*.png']}\nend\n",
        [
            'Flutter plugin "bad_bundles": ios/bad_bundles.podspec:3 ' +
            "declares resource_bundles ({'Assets' => ['Assets/*.png']})" + _MSG5_TAIL,
        ],
    ),
    _fail_case(
        "empty_bundle_list",
        "empty_b",
        "Pod::Spec.new do |s|\n  s.resource_bundles = {'Empty' => []}\nend\n",
        ['Flutter plugin "empty_b": ios/empty_b.podspec:2 declares resource_bundles', "flutter.plugin_overlays"],
    ),
    _fail_case(
        "non_literal_interp",
        "interp_pkg",
        'Pod::Spec.new do |s|\n  s.frameworks = "#{dynamic_fw}"\nend\n',
        ['Flutter plugin "interp_pkg": ios/interp_pkg.podspec:2 declares frameworks ("#{dynamic_fw}")'],
    ),
    _fail_case(
        "pct_w_interp",
        "pct_pkg",
        "Pod::Spec.new do |s|\n  s.weak_frameworks = %W[#{dynamic_fw}]\nend\n",
        ['Flutter plugin "pct_pkg": ios/pct_pkg.podspec:2 declares weak_frameworks (%W[#{dynamic_fw}])'],
    ),
    _fail_case(
        "non_literal_var",
        "var_pkg",
        "Pod::Spec.new do |s|\n  s.libraries = extra_libs\nend\n",
        ['Flutter plugin "var_pkg": ios/var_pkg.podspec:2 declares libraries (extra_libs)'],
    ),
    _fail_case(
        "traversal_privacy",
        "trav_pkg",
        "Pod::Spec.new do |s|\n  s.resources = '../PrivacyInfo.xcprivacy'\nend\n",
        ['Flutter plugin "trav_pkg": ios/trav_pkg.podspec:2 declares resources (\'../PrivacyInfo.xcprivacy\')'],
    ),
    _fail_case(
        "abs_privacy",
        "abs_pkg",
        "Pod::Spec.new do |s|\n  s.resource_bundles = {'p' => ['/etc/PrivacyInfo.xcprivacy']}\nend\n",
        ['Flutter plugin "abs_pkg": ios/abs_pkg.podspec:2 declares resource_bundles', "/etc/PrivacyInfo.xcprivacy"],
    ),
    _fail_case(
        "multi_podspec_sorted",
        "multi_pkg",
        "",
        ['Flutter plugin "multi_pkg": multiple podspecs found in ios: alpha.podspec, zeta.podspec'],
        mode = "multi",
    ),
    # The podspec refuses the iOS side before its native dependencies are
    # resolved (the hub's native-deps file is missing here, which would fail
    # the fetch), and the refusal stands in the iOS libraries' place.
    _fail_case(
        "before_deps_order",
        "flutter_inappwebview_ios",
        "",
        [
            'name = "flutter_inappwebview_ios_apple_ios_unbuildable"',
            'Flutter plugin \\"flutter_inappwebview_ios\\": its ios side cannot be built: ' +
            'Flutter plugin \\"flutter_inappwebview_ios\\": ios/flutter_inappwebview_ios.podspec:17 declares resources',
        ],
        mode = "before_deps",
    ),
]

def _declare_failure_probes(name):
    """Declare negative podspec parsing, discovery, and ordering `analysistest` targets."""
    test_names = []
    for case in _FAILURE_CASES:
        probe_name = "%s_%s_probe" % (name, case.suffix)
        test_name = "%s_%s_failure_test" % (name, case.suffix)
        _podspec_failure_probe(
            name = probe_name,
            mode = case.mode,
            path = case.path,
            plugin = case.plugin,
            text = case.text,
            tags = ["manual"],
        )
        _expect_failure_test(
            name = test_name,
            target_under_test = ":" + probe_name,
            expected_messages = case.expected,
        )
        test_names.append(":" + test_name)
    return test_names

def _declare_plugin_library_tests(name):
    """Declare `flutter_apple_plugin_library` pure-Swift and ObjC tests."""
    write_file(
        name = name + "_swift_src",
        out = name + "_PureSwift.swift",
        content = ["import Flutter", "public class PureSwiftPlugin {}"],
        tags = ["manual"],
    )
    write_file(
        name = name + "_objc_src",
        out = name + "_ObjcPlugin.m",
        content = ["int podspec_objc_symbol(void) { return 0; }"],
        tags = ["manual"],
    )
    swift_plugin = name + "_pure_swift_plugin"
    flutter_apple_plugin_library(
        name = swift_plugin,
        srcs = [name + "_PureSwift.swift"],
        module_name = "pure_swift_plugin",
        platform = "ios",
        linkopts = ["-ObjC"],
        sdk_frameworks = ["AVFoundation"],
        weak_sdk_frameworks = ["MetricKit"],
        sdk_dylibs = ["c++"],
        tags = ["manual"],
    )
    objc_plugin = name + "_objc_plugin"
    flutter_apple_plugin_library(
        name = objc_plugin,
        srcs = [name + "_ObjcPlugin.m"],
        module_name = "objc_plugin",
        platform = "ios",
        sdk_frameworks = ["AVFoundation"],
        weak_sdk_frameworks = ["MetricKit"],
        sdk_dylibs = ["sqlite3"],
        tags = ["manual"],
    )
    after = native.existing_rules()
    swift_target = after[swift_plugin]
    objc_inner = after["_" + objc_plugin + "__objc"]
    _plugin_macro_surface_test(
        name = name + "_plugin_macro_surface_test",
        swift_linkopts = [str(x) for x in swift_target.get("linkopts", [])],
        objc_linkopts = [str(x) for x in objc_inner.get("linkopts", [])],
    )
    _pure_swift_ccinfo_test(
        name = name + "_pure_swift_ccinfo_test",
        target_under_test = ":" + swift_plugin,
    )
    return [
        ":" + name + "_plugin_macro_surface_test",
        ":" + name + "_pure_swift_ccinfo_test",
    ]

def _vendored_skipped_when_swiftpm_model_and_manifest_test_impl(ctx):
    env = unittest.begin(ctx)
    podspec = "\n".join([
        "Pod::Spec.new do |s|",
        "  s.name = 'webrtc_plug'",
        "  s.vendored_frameworks = 'Frameworks/WebRTC.xcframework'",
        "  s.ios.vendored_libraries = 'Libs/libhelper.a'",
        "  s.frameworks = 'AVFoundation'",
        "  s.pod_target_xcconfig = { 'GCC_PREPROCESSOR_DEFINITIONS' => 'USE_WEBRTC=1' }",
        "end",
    ])
    files_with_manifest = {
        "ios/webrtc_plug.podspec": podspec,
        "ios/webrtc_plug/Package.swift": "// swift-tools-version: 5.9\n",
    }
    mock_with_model = _mock_ctx(files_with_manifest, has_swiftpm_model = True)
    with_model = detect_apple_podspecs(
        mock_with_model,
        "webrtc_plug",
        [],
        ["ios/Classes"],
        False,
        False,
        skip_ios_vendored = True,
    )
    asserts.equals(env, None, with_model.ios_error)
    asserts.equals(env, ["AVFoundation"], with_model.ios_podspec.frameworks)
    asserts.equals(env, ["USE_WEBRTC=1"], with_model.ios_podspec.defines)

    # Without skip_ios_vendored (e.g. without swiftpm_model or without Package.swift), vendored lines stay refused.
    without_skip = detect_apple_podspecs(
        mock_with_model,
        "webrtc_plug",
        [],
        ["ios/Classes"],
        False,
        False,
        skip_ios_vendored = False,
    )
    asserts.true(env, "vendored_frameworks" in without_skip.ios_error, without_skip.ios_error)

    # `with_apple_podspecs` skips iOS vendored lines automatically when `has_swiftpm_model = True` and `Package.swift` exists,
    # and keeps refusing when `has_swiftpm_model = False` or `Package.swift` is absent.
    auto_skip = with_apple_podspecs(
        _mock_ctx(files_with_manifest, has_swiftpm_model = True),
        "webrtc_plug",
        struct(macos_srcs = [], ios_srcs = ["ios/Classes"]),
    )
    asserts.equals(env, None, auto_skip.ios_podspec_error)
    asserts.equals(env, ["AVFoundation"], auto_skip.ios_podspec.frameworks)

    no_model = with_apple_podspecs(
        _mock_ctx(files_with_manifest, has_swiftpm_model = False),
        "webrtc_plug",
        struct(macos_srcs = [], ios_srcs = ["ios/Classes"]),
    )
    asserts.true(env, "vendored_frameworks" in no_model.ios_podspec_error, no_model.ios_podspec_error)

    no_manifest = with_apple_podspecs(
        _mock_ctx({"ios/webrtc_plug.podspec": podspec}, has_swiftpm_model = True),
        "webrtc_plug",
        struct(macos_srcs = [], ios_srcs = ["ios/Classes"]),
    )
    asserts.true(env, "vendored_frameworks" in no_manifest.ios_podspec_error, no_manifest.ios_podspec_error)

    # Stand-in contexts with only `path` and `read` (no `attr`, like `flutter_project_plugins`)
    # keep the pre-model behaviour (`skip_ios_vendored = False`).
    bare_ctx = struct(
        path = lambda p: struct(exists = p in files_with_manifest, is_dir = False, readdir = lambda: []),
        read = lambda p: files_with_manifest[p],
    )
    bare_detected = detect_apple_plugin_sources(
        bare_ctx,
        "webrtc_plug",
        struct(platforms = {"ios": {"pluginClass": "WebrtcPlug"}}),
    )
    asserts.equals(env, None, bare_detected.ios_podspec_error)
    bare_podspecs = with_apple_podspecs(
        bare_ctx,
        "webrtc_plug",
        struct(macos_srcs = [], ios_srcs = ["ios/Classes"]),
    )
    asserts.true(env, "vendored_frameworks" in bare_podspecs.ios_podspec_error, bare_podspecs.ios_podspec_error)
    return unittest.end(env)

def _mock_ctx(files, has_swiftpm_model = False):
    return struct(
        attr = struct(has_swiftpm_model = has_swiftpm_model),
        path = lambda p: struct(
            exists = p in files,
            is_dir = False,
            readdir = lambda: [],
        ),
        read = lambda p: files[p],
    )

_vendored_skipped_when_swiftpm_model_and_manifest_test = unittest.make(_vendored_skipped_when_swiftpm_model_and_manifest_test_impl)

def _privacy_bundle_names_test_impl(ctx):
    """Verify podspec `resource_bundles` bundle keys and `#{s.module_name}` interpolation flow into BUILD content."""
    env = unittest.begin(ctx)
    spec = """\
Pod::Spec.new do |s|
  s.name = 'camera_avfoundation'
  s.module_name = 'CameraModule'
  s.resource_bundles = {
    "#{s.module_name}_Privacy" => ['Sources/Resources/PrivacyInfo.xcprivacy'],
    'VendorSDK_privacy.bundle' => ['Vendor/PrivacyInfo.xcprivacy'],
  }
end
"""
    res = read_plugin_podspec(spec, "ios/camera_avfoundation.podspec", "camera_avfoundation", "ios")
    asserts.equals(env, None, res.error)
    asserts.equals(
        env,
        [
            ("CameraModule_Privacy", "Sources/Resources/PrivacyInfo.xcprivacy"),
            ("VendorSDK_privacy", "Vendor/PrivacyInfo.xcprivacy"),
        ],
        res.privacy_bundle_manifests,
    )

    rendered = plugin_privacy_files_arg(
        ["macos/PrivacyInfo.xcprivacy"],
        ["ios/Sources/Resources/PrivacyInfo.xcprivacy", "ios/Vendor/PrivacyInfo.xcprivacy"],
        apple_macos_privacy_bundles = {},
        apple_ios_privacy_bundles = {
            "ios/Sources/Resources/PrivacyInfo.xcprivacy": "CameraModule_Privacy",
            "ios/Vendor/PrivacyInfo.xcprivacy": "VendorSDK_privacy",
        },
    )
    asserts.true(env, "apple_privacy_bundles = select({" in rendered, rendered)
    asserts.true(env, '"ios/Sources/Resources/PrivacyInfo.xcprivacy": "CameraModule_Privacy",' in rendered, rendered)
    asserts.true(env, '"ios/Vendor/PrivacyInfo.xcprivacy": "VendorSDK_privacy",' in rendered, rendered)

    spoke = make_flutter_plugin_build_content(
        name = "camera_avfoundation",
        deps = [],
        language_version = "3.4",
        plugin_platforms_json = '{"ios":{"pluginClass":"CameraPlugin"}}',
        apple_macos_srcs_dirs = [],
        apple_ios_srcs_dirs = ["ios/Classes"],
        apple_macos_include_dirs = [],
        apple_ios_include_dirs = [],
        apple_macos_privacy_manifests = [],
        apple_ios_privacy_manifests = ["ios/Sources/Resources/PrivacyInfo.xcprivacy"],
        apple_ios_privacy_bundles = {"ios/Sources/Resources/PrivacyInfo.xcprivacy": "CameraModule_Privacy"},
        linux_src_dir = None,
        windows_src_dir = None,
    )
    asserts.true(env, '"ios/Sources/Resources/PrivacyInfo.xcprivacy": "CameraModule_Privacy",' in spoke, spoke)
    return unittest.end(env)

_privacy_bundle_names_test = unittest.make(_privacy_bundle_names_test_impl)

def podspec_read_test_suite(name):
    """Defines CocoaPods podspec reader unit and analysis tests.

    Args:
        name: Name prefix for the declared test targets.
    """
    small_unittest_suite(
        name + "_unit",
        _webrtc_and_normalization_test,
        _all_value_forms_test,
        _scoping_and_platforms_test,
        _legacy_privacy_and_darwin_discovery_test,
        _privacy_bundle_names_test,
        _refusal_is_per_platform_test,
        _error_message_wording_test,
        _pod_dependencies_test,
        _unscoped_subspec_platform_test,
        _statement_order_and_toplevel_platform_test,
        _vendored_skipped_when_swiftpm_model_and_manifest_test,
    )
    native.test_suite(
        name = name,
        tests = [":" + name + "_unit"] + _declare_plugin_library_tests(name) + _declare_failure_probes(name),
    )
