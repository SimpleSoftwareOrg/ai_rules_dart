"""Golden test: an app without `swiftpm_model.json` renders the BUILD text it rendered before the model.

`pinned_build_golden_test.golden` is the text `origin/main` (before the SwiftPM model) renders for the
fixtures below: a pinned `swift_package_*` package with C-family libraries that have deps, and a
plugin spoke with local sibling targets that link a pinned product. This test renders them with the
checked-out rules and diffs the result with that file, so a change that reaches a pinned package fails
here whatever the module it touches (the third time a review found one by hand).

To regenerate it for an intended change of the pinned output (a breaking one: `!` and a `Changelog:`
line), build `//flutter/tests:pinned_build_golden_test_actual` and copy `bazel-bin/flutter/tests/pinned_build_golden_test_actual.txt`.
"""

# Every change of `git diff origin/main -- rules_flutter/flutter` outside the model-only files, and why
# it cannot reach an app without `swiftpm_model.json` (the text is what this test pins; the rest is
# what no text shows):
#
# - `private/swiftpm_clang.bzl`, `swiftpm_translate.bzl` (`enable_modules`, `generates_header`, the
#   module-maps load): read through `getattr(files, ..., False)`; only the model reader
#   (`flutter_pub_apple_swiftpm.bzl`) sets them. Pinned: the golden's package section.
# - `private/swiftpm_settings.bzl` (`within_package`): only the model's `_setting` sets it.
# - `private/flutter_pub_apple_local_targets.bzl`, `flutter_pub_apple_local.bzl` (`product_labels`):
#   `_local_deps` adds only labels for which `swiftpm_is_model_label` holds; a pinned label
#   (`@<hub>__swiftpm-<identity>`) renders as before. Pinned: the golden's spoke section.
# - `private/flutter_pub_apple.bzl` (`dep_modules`): emitted only for a model label.
# - `private/flutter_apple_plugin_library.bzl`: `dep_modules` defaults to False, which skips the
#   module-maps target, the copt, the implementation dep and the extra `deps` of the module target.
# - `private/flutter_apple_plugin_library.bzl`, `flutter_apple_plugin_resources.bzl`,
#   `flutter_apple_plugins_aggregator.bzl` (`resource_info`): `flutter_plugin` runs no aspect and needs no
#   Apple toolchain; the resource target is emitted for a library with `dep_modules`, and the spoke lists
#   it in `macos_libs`/`ios_libs` only for a model label (`_with_apple_resource_libs`). A pinned library
#   has none, so nothing is merged or bundled.
# - `private/flutter_pub_apple_swiftpm_repo.bzl`, `swiftpm_header_reach.bzl`, `swiftpm_module_maps.bzl`,
#   `flutter_pub_apple_swiftpm.bzl`: repository rules and rules of the model's package repositories.
# - `private/BUILD.bazel`, `tests/`: `bzl_library` targets and tests, no BUILD text of an app.

load("@bazel_skylib//rules:diff_test.bzl", "diff_test")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("//flutter/private:flutter_pub_apple.bzl", "apple_plugin_targets")
load("//flutter/private:flutter_pub_apple_local.bzl", "apply_apple_native_deps")
load("//flutter/private:swiftpm_manifest.bzl", "parse_swiftpm_package")
load("//flutter/private:swiftpm_translate.bzl", "translate_swiftpm_package")

visibility(["//flutter/tests/..."])

_SHA = "55fc8a63f655a09d9216f2c9bc062c508f98d4eca4b8ebefaf295a3ea4ac8f22"

_RESOLVED = """{
  "pins" : [
    {
      "identity" : "bigint",
      "kind" : "remoteSourceControl",
      "location" : "https://github.com/attaswift/BigInt.git",
      "state" : {
        "revision" : "63feef7820abb1a8fb08587d7da56bb0b7db8751",
        "version" : "6.0.1"
      }
    }
  ],
  "version" : 3
}
"""

# A pinned package: two C-family libraries with deps (one on a Swift target, one on a C target), and a
# Swift target that links the C one.
_PACKAGE = """// swift-tools-version:5.9
import PackageDescription
let package = Package(
    name: "Shims",
    products: [.library(name: "Shims", targets: ["Shims"])],
    targets: [
        .target(name: "Shims", dependencies: [.target(name: "Help", condition: .when(platforms: [.iOS])), "Core"], cSettings: [.define("SHIMMED"), .headerSearchPath("detail")]),
        .target(name: "Core", dependencies: ["Base"]),
        .target(name: "Base"),
        .target(name: "Help"),
    ],
)
"""

def _package_files():
    return {
        "Shims": struct(dir = "pkg/Sources/Shims", srcs = [], c_srcs = ["pkg/Sources/Shims/Shims.c"], public_hdrs = ["pkg/Sources/Shims/include/Shims.h"], private_hdrs = ["pkg/Sources/Shims/secret.h"], explicit_map = "pkg/Sources/Shims/include/module.modulemap", map_in_include = True),
        "Core": struct(dir = "pkg/Sources/Core", srcs = [], c_srcs = ["pkg/Sources/Core/Core.m"], public_hdrs = ["pkg/Sources/Core/include/Core.h"], private_hdrs = [], explicit_map = None, map_in_include = False),
        "Base": struct(dir = "pkg/Sources/Base", srcs = [], c_srcs = ["pkg/Sources/Base/Base.c"], public_hdrs = ["pkg/Sources/Base/include/Base.h"], private_hdrs = [], explicit_map = None, map_in_include = False),
        "Help": struct(dir = "pkg/Sources/Help", srcs = ["pkg/Sources/Help/Help.swift"]),
    }

# A plugin whose primary target links a pinned product and a Swift sibling, and has a C-family sibling.
_PLUGIN = """// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "spm_bigint_plugin",
    platforms: [.iOS("12.0")],
    products: [.library(name: "spm_bigint_plugin", targets: ["spm_bigint_plugin"])],
    dependencies: [.package(url: "https://github.com/attaswift/BigInt.git", exact: "6.0.1")],
    targets: [
        .target(name: "spm_bigint_plugin", dependencies: [.product(name: "BigInt", package: "BigInt"), "Helper", "Native"]),
        .target(name: "Helper"),
        .target(name: "Native", dependencies: [.product(name: "BigInt", package: "BigInt")]),
    ],
)
"""

def _spoke():
    files = {
        "//:Package.resolved": _RESOLVED,
        "//:package_sha256.json": '{"bigint": "%s"}' % _SHA,
        "ios/spm_bigint_plugin/Package.swift": _PLUGIN,
        "ios/spm_bigint_plugin/Sources/Helper/Helper.swift": "public enum Helper {}\n",
        "ios/spm_bigint_plugin/Sources/Native/Native.m": "int native(void) { return 1; }\n",
        "ios/spm_bigint_plugin/Sources/Native/include/Native.h": "int native(void);\n",
    }
    dirs = {
        "ios/spm_bigint_plugin/Sources": [("spm_bigint_plugin", True), ("Helper", True), ("Native", True)],
        "ios/spm_bigint_plugin/Sources/Helper": [("Helper.swift", False)],
        "ios/spm_bigint_plugin/Sources/Native": [("Native.m", False), ("include", True)],
        "ios/spm_bigint_plugin/Sources/Native/include": [("Native.h", False)],
    }
    written = {}

    def _file(rel, content):
        written[rel] = content

    def _path(rel):
        key = str(rel)
        children = [struct(basename = name, is_dir = is_d) for name, is_d in dirs.get(key, [])]
        return struct(
            exists = key in files or key in dirs,
            is_dir = key in dirs,
            basename = key[key.rfind("/") + 1:],
            readdir = lambda: children,
        )

    fake = struct(
        attr = struct(
            plugin_native_deps = None,
            podfile_lock = None,
            package_resolved = "//:Package.resolved",
            package_sha256 = "//:package_sha256.json",
            ios_native_deps = None,
            hub_name = "deps",
            lock_packages = ["spm_bigint_plugin"],
            pubspec_lock = "//:pubspec.lock",
            scc_targets = {},
            plugin_defines = [],
        ),
        path = _path,
        read = lambda rel: files[str(rel)],
        file = _file,
    )
    srcs = ["ios/spm_bigint_plugin/Sources/spm_bigint_plugin"]
    apple = struct(macos_srcs = [], ios_srcs = srcs, macos_podspec = None, ios_podspec = None)
    base = apple_plugin_targets("spm_bigint_plugin", srcs, [], "ios")
    return apply_apple_native_deps(fake, "spm_bigint_plugin", apple, base)

def _render():
    """The BUILD text of the pinned fixtures, one section after the other."""
    parsed = parse_swiftpm_package("shims", _PACKAGE)
    if not parsed.ok:
        fail(parsed.error)
    translated = translate_swiftpm_package("shims", "deps", parsed.model, ["shims"], _package_files())
    if not translated.ok:
        fail(translated.error)
    return "# --- pinned package ---\n" + translated.text + "\n# --- plugin spoke ---\n" + _spoke() + "\n"

def pinned_build_golden_test(name):
    """Declares the render of the pinned fixtures and its diff with the checked-in golden.

    Args:
        name: Prefix for every target declared here.
    """
    write_file(
        name = name + "_actual",
        out = name + "_actual.txt",
        content = [_render()],
    )
    diff_test(
        name = name,
        file1 = name + ".golden",
        file2 = name + "_actual.txt",
        size = "small",
    )
