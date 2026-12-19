"""Lazy pinned repository for `OrderedSet` (used by `ext/flutter_inappwebview_ios`).

`flutter_inappwebview_ios` 1.x (`ios/flutter_inappwebview_ios.podspec`) depends on
`OrderedSet ~> 6.0.3` (`Weebly/OrderedSet`), which has no entry in an app's
`swiftpm_model.json` when only `flutter_inappwebview_ios` uses it (the plugin
itself has no `Package.swift`).

This repository rule is lazy: Bazel fetches it only when a build actually reaches
`flutter_inappwebview_ios` on iOS. If the app's `swiftpm_model.json` already
reaches `orderedset` (for example from another SwiftPM plugin),
`extensions.bzl` passes that `swift_orderedset_<sha256>` repository name and
this rule emits an `alias` to `@<swiftpm_repo>//:OrderedSet` without
downloading anything, so `OrderedSet` is never compiled or linked twice.

Provenance:
- `flutter_inappwebview_ios` 1.1.2 podspec: `s.dependency 'OrderedSet', '~>6.0.3'`
- CocoaPods trunk (`https://trunk.cocoapods.org/api/v1/pods/OrderedSet/specs/6.0.3`):
  resolves `OrderedSet` `6.0.3` to `https://github.com/Weebly/OrderedSet.git` tag `v6.0.3`
- Archive URL: `https://github.com/Weebly/OrderedSet/archive/refs/tags/v6.0.3.tar.gz`
- Verified SHA-256: `97c20e51126c924f5eff9c62ff237dfc0820b68460641586eabce3e45e370e7d`
"""

load(":download.bzl", "pinned_download_and_extract")

visibility(["//flutter/..."])

ORDEREDSET_VERSION = "6.0.3"
ORDEREDSET_URL = "https://github.com/Weebly/OrderedSet/archive/refs/tags/v6.0.3.tar.gz"
ORDEREDSET_SHA256 = "97c20e51126c924f5eff9c62ff237dfc0820b68460641586eabce3e45e370e7d"
ORDEREDSET_STRIP_PREFIX = "OrderedSet-6.0.3"

def orderedset_build_content(swiftpm_repo = ""):
    """Return the `BUILD.bazel` text for the `flutter_orderedset` repository.

    Args:
        swiftpm_repo: Canonical repository name (`swift_orderedset_<sha256>`)
            when `OrderedSet` is already provided by `swiftpm_model.json`, or
            `""` to build the pinned standalone `OrderedSet` 6.0.3 archive.

    Returns:
        BUILD.bazel content string.
    """
    if swiftpm_repo:
        return """\
alias(
    name = "OrderedSet",
    actual = "@{repo}//:OrderedSet",
    visibility = ["//visibility:public"],
)
""".format(repo = swiftpm_repo)

    return """\
load("@rules_swift//swift:swift.bzl", "swift_library")

swift_library(
    name = "OrderedSet",
    srcs = ["Sources/OrderedSet.swift"],
    copts = ["-swift-version", "5"],
    module_name = "OrderedSet",
    tags = ["manual"],
    visibility = ["//visibility:public"],
)
"""

def _flutter_orderedset_repo_impl(ctx):
    if ctx.attr.conflict:
        fail(ctx.attr.conflict)
    swiftpm_repo = ctx.attr.swiftpm_repo
    if not swiftpm_repo:
        pinned_download_and_extract(
            ctx,
            url = ORDEREDSET_URL,
            sha256 = ORDEREDSET_SHA256,
            strip_prefix = ORDEREDSET_STRIP_PREFIX,
        )
    ctx.file("BUILD.bazel", orderedset_build_content(swiftpm_repo = swiftpm_repo))
    return ctx.repo_metadata(reproducible = True)

flutter_orderedset_repo = repository_rule(
    implementation = _flutter_orderedset_repo_impl,
    attrs = {
        "conflict": attr.string(
            default = "",
            doc = "When set, the fetch fails with this message: the workspace's `swiftpm_model` files pin `OrderedSet` in more than one version.",
        ),
        "swiftpm_repo": attr.string(
            default = "",
            doc = "Existing `swift_orderedset_<sha256>` repo name when `swiftpm_model` already provides `OrderedSet`.",
        ),
    },
    doc = "Provides `@flutter_orderedset//:OrderedSet` for `flutter_inappwebview_ios`, reusing an existing `swiftpm_model` `OrderedSet` repository when present or lazily fetching pinned `OrderedSet` 6.0.3.",
)
