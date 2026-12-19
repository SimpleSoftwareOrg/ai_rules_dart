"""`flutter_test_assets`: one debug `flutter_assets/` tree for many `flutter_test`s.

A project's `flutter_test`s with the same `pubspec.yaml` and `pubspec_srcs` write
the same debug `flutter_assets/` tree (the compiled framework shaders, asset
manifests, and `NOTICES`). `flutter_test_assets` bundles that tree once, from
its own `deps` and `pub_packages`: the `flutter_test` macro declares one hidden
target per project package for its qualifying tests, and `//flutter:test_assets`
shares one tree across pubspec-less tests.
"""

load("@rules_dart//dart:providers.bzl", "DartInfo")
load("//flutter/private:common.bzl", "declare_flutter_assets_dir")
load("//flutter/private:flutter_bundle.bzl", "BUNDLE_ATTRS", "flutter_bundle", "project_hub_packages")

visibility(["//flutter/..."])

TEST_ASSETS_TARGET = "_flutter_test_assets"

def _flutter_test_assets_impl(ctx):
    flutter_sdk_info = ctx.toolchains["@rules_flutter//flutter:toolchain_type"].flutter_sdk_info
    tree = declare_flutter_assets_dir(ctx)
    flutter_bundle(
        ctx,
        flutter_sdk_info,
        tree,
        target_platform = "tester",
        mode = "debug",
    )
    return [DefaultInfo(files = depset([tree]))]

flutter_test_assets = rule(
    implementation = _flutter_test_assets_impl,
    attrs = {
        "deps": attr.label_list(
            doc = "The packages whose assets and licences the tree holds.",
            providers = [DartInfo],
        ),
        "package_name": attr.string(
            doc = "The name of the synthesized project; defaults to the target's name.",
        ),
    } | BUNDLE_ATTRS,
    toolchains = ["@rules_flutter//flutter:toolchain_type"],
    doc = "Bundles the debug `flutter_assets/` tree `flutter_test` runs with, once, " +
          "for tests to share via `flutter_test.test_assets` or " +
          "`--@rules_flutter//flutter:test_assets=<this target>`. A test " +
          "using it sees this target's `NOTICES`, not one built from its own closure.",
)

def _normalized_labels(labels):
    """Sorted unique canonical label strings for a label list/tuple, or None if unreadable."""
    if labels == None:
        return []
    if type(labels) not in ("list", "tuple"):
        return None
    seen = {}
    for item in labels:
        if type(item) == "string":
            lbl = native.package_relative_label(item)
        elif type(item) == "Label":
            lbl = item
        else:
            return None
        seen[str(lbl)] = True
    return sorted(seen.keys())

def _label_or_none(value):
    if type(value) == "string":
        return native.package_relative_label(value)
    if type(value) == "Label":
        return value
    return None

def _matches_existing_test_assets(existing, expected_pubspec, expected_srcs, expected_packages):
    if existing.get("kind") != "flutter_test_assets":
        return False
    if existing.get("deps") or existing.get("asset_transformers") or existing.get("build_name") or existing.get("build_number"):
        return False
    if _label_or_none(existing.get("pubspec")) != expected_pubspec:
        return False
    if _label_or_none(existing.get("pub_packages")) != expected_packages:
        return False
    return _normalized_labels(existing.get("pubspec_srcs")) == expected_srcs

_NO_TEST_ASSETS = Label("//flutter/private:no_test_assets")

# A helper of the macros that sets an argument, not a macro of its own.
# buildifier: disable=unnamed-macro
def project_test_assets(name, kwargs, projects, hub_packages = None):
    """Shares one `flutter_test_assets` target across a project's matching `flutter_test`s.

    Handles `test_assets = False` (replaced with `//flutter/private:no_test_assets`
    so the rule's `attr.label` never sees a bool and neither per-project sharing
    nor `//flutter:test_assets` applies).

    In a project's own package (`projects`), when `test_assets` is unset,
    `pubspec` is the package's `pubspec.yaml`, `pub_packages` is the project's
    default hub packages, `pubspec_srcs` is a readable list, and none of
    `asset_transformers`, `build_name`, or `build_number` is set, declares one
    hidden `flutter_test_assets` target on the first qualifying call
    (`native.existing_rule`) and points matching tests at it via
    `kwargs["test_assets"]`.

    Args:
      name: The calling target's name, for diagnostics.
      kwargs: The calling target's arguments; changed in place.
      projects: The `PROJECTS` table of `@flutter_projects//:index.bzl`.
      hub_packages: Optional override of `project_hub_packages()`, for tests.
    """
    test_assets = kwargs.get("test_assets")
    if type(test_assets) == "bool":
        if test_assets:
            fail("//%s:%s: `test_assets` must be a `flutter_test_assets` target, `None`, or `False`, got %r" % (native.package_name(), name, test_assets))
        kwargs["test_assets"] = _NO_TEST_ASSETS
        return
    if test_assets != None:
        return

    if native.repo_name():
        return
    project = projects.get(native.package_name())
    if project == None:
        return
    asset_transformers = kwargs.get("asset_transformers")
    if asset_transformers != None and (type(asset_transformers) != "dict" or asset_transformers):
        return
    if kwargs.get("build_name") or kwargs.get("build_number"):
        return

    expected_pubspec = native.package_relative_label("pubspec.yaml")
    if _label_or_none(kwargs.get("pubspec")) != expected_pubspec:
        return

    expected_packages = hub_packages if hub_packages != None else project_hub_packages()
    if expected_packages == None or _label_or_none(kwargs.get("pub_packages")) != expected_packages:
        return

    expected_srcs = _normalized_labels(kwargs.get("pubspec_srcs"))
    if expected_srcs == None:
        return

    existing = native.existing_rule(TEST_ASSETS_TARGET)
    if existing == None:
        flutter_test_assets(
            name = TEST_ASSETS_TARGET,
            package_name = getattr(project, "name", "") or "",
            pubspec = "pubspec.yaml",
            pubspec_srcs = list(kwargs.get("pubspec_srcs") or []),
            pub_packages = expected_packages,
            tags = ["manual"],
            testonly = True,
            visibility = ["//visibility:private"],
        )
        kwargs["test_assets"] = ":" + TEST_ASSETS_TARGET
    elif _matches_existing_test_assets(existing, expected_pubspec, expected_srcs, expected_packages):
        kwargs["test_assets"] = ":" + TEST_ASSETS_TARGET
