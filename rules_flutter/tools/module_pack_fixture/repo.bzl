"""The two external repositories of `//flutter/tests:module_pack_test`; `:shared_test_part_test` uses the first.

`package:flutter`'s has the BUILD file that the rules write for the SDK's own, over two small sources. So a target
that the rules divide from it later is in the test by itself.
"""

# buildifier: disable=bzl-visibility
load("@rules_dart//dart/pub/internal:pub_lock_package.bzl", "scan_lib_env_files")
load("//flutter/private:flutter_sdk_package.bzl", "app_env_libraries", "make_flutter_sdk_build_content")

visibility("public")

_FLUTTER = {
    "lib/flavor.dart": "const String? fixtureFlavor = String.fromEnvironment('FLUTTER_APP_FLAVOR');\n",
    "lib/flutter.dart": "export 'flavor.dart';\n\nint fixtureValue() => 1;\n",
}

_OTHER = {
    "BUILD.bazel": """load("@rules_flutter//flutter:defs.bzl", "flutter_library")

flutter_library(
    name = "other",
    package_name = "other",
    srcs = ["lib/other.dart"],
    visibility = ["//visibility:public"],
    deps = ["@module_pack_flutter//:flutter"],
)
""",
    "lib/other.dart": "import 'package:flutter/flutter.dart';\n\nint otherValue() => fixtureValue();\n",
}

def _module_pack_repo_impl(repository_ctx):
    flutter = repository_ctx.attr.package_name == "flutter"
    for path, content in (_FLUTTER if flutter else _OTHER).items():
        repository_ctx.file(path, content, executable = False)
    if flutter:
        repository_ctx.file("BUILD.bazel", make_flutter_sdk_build_content(
            name = "flutter",
            deps = [],
            language_version = "3.11",
            hub_name = "",
            library_digests = False,
            app_env = app_env_libraries(scan_lib_env_files(repository_ctx), repository_ctx.read),
        ), executable = False)

module_pack_repo = repository_rule(
    implementation = _module_pack_repo_impl,
    doc = "`package:flutter` as the rules write it for an SDK, or a library that depends on it.",
    attrs = {"package_name": attr.string(mandatory = True, values = ["flutter", "other"])},
)
