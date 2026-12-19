"""Analysis tests of what the macros of `//dart:defs.bzl` default for a project's targets."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//dart/private:project_defaults.bzl", "add_project_files", "partition_test_tree_names", "project_identity_error")

_AttrsInfo = provider(
    doc = "The attributes the macro passed to the rule.",
    fields = ["language_version", "package_name", "identity_from_pubspec", "has_public_identity_from_pubspec", "pubspec", "data"],
)

def _attrs_aspect_impl(_target, ctx):
    attr = ctx.rule.attr
    pubspec = getattr(attr, "pubspec", None)
    return [_AttrsInfo(
        language_version = attr.language_version,
        package_name = attr.package_name,
        identity_from_pubspec = getattr(attr, "_identity_from_pubspec", False),
        has_public_identity_from_pubspec = hasattr(attr, "identity_from_pubspec"),
        pubspec = str(pubspec.label) if pubspec else None,
        data = [str(d.label) for d in getattr(attr, "data", [])],
    )]

_attrs_aspect = aspect(implementation = _attrs_aspect_impl)

def _project_defaults_test_impl(ctx):
    env = analysistest.begin(ctx)
    got = analysistest.target_under_test(env)[_AttrsInfo]
    asserts.false(env, got.has_public_identity_from_pubspec, "public rule must not expose identity_from_pubspec")
    asserts.equals(env, ctx.attr.language_version, got.language_version, "language_version")
    asserts.equals(env, ctx.attr.package_name, got.package_name, "package_name")
    if ctx.attr.identity_from_pubspec != "":
        asserts.equals(env, ctx.attr.identity_from_pubspec == "True", got.identity_from_pubspec, "identity_from_pubspec")
    asserts.equals(env, ctx.attr.pubspec or None, got.pubspec, "pubspec")
    asserts.equals(env, sorted(ctx.attr.data), sorted(got.data), "data")
    return analysistest.end(env)

# What a target of the fixture project passes to its rule.
project_defaults_test = analysistest.make(
    _project_defaults_test_impl,
    attrs = {
        "language_version": attr.string(),
        "package_name": attr.string(),
        "identity_from_pubspec": attr.string(doc = "`True`, `False`, or empty for a rule without the attribute."),
        "pubspec": attr.string(),
        "data": attr.string_list(),
    },
    extra_target_under_test_aspects = [_attrs_aspect],
)

def _refused_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, ctx.attr.message)
    return analysistest.end(env)

# A target of the fixture project whose defaults contradict what it states
# elsewhere, and the error that says what to change.
project_defaults_refused_test = analysistest.make(
    _refused_test_impl,
    attrs = {"message": attr.string(mandatory = True)},
    expect_failure = True,
)

def _rejects_identity_from_pubspec_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, None, project_identity_error({}))
    for val in (True, False, None):
        err = project_identity_error({"identity_from_pubspec": val})
        asserts.true(env, err != None and "identity_from_pubspec" in err, "expected error for %r, got %r" % (val, err))
    return unittest.end(env)

rejects_identity_from_pubspec_test = unittest.make(_rejects_identity_from_pubspec_test_impl)

def _partition_test_tree_names_test_impl(ctx):
    env = unittest.begin(ctx)

    empty = partition_test_tree_names([], [])
    asserts.equals(env, [], empty.test_data)
    asserts.equals(env, [], empty.test_configs)
    asserts.equals(env, [], empty.unlabelable)

    clean = partition_test_tree_names(
        ["test/a.png", "test/two words.txt", "test/dir/sub-1_2.json"],
        ["flutter_test_config.dart", "test/flutter_test_config.dart"],
    )
    asserts.equals(env, ["test/a.png", "test/two words.txt", "test/dir/sub-1_2.json"], clean.test_data)
    asserts.equals(env, ["flutter_test_config.dart", "test/flutter_test_config.dart"], clean.test_configs)
    asserts.equals(env, [], clean.unlabelable)

    mixed = partition_test_tree_names(
        [
            "test/ok.png",
            "test/bad:colon.png",
            "test/bad\\slash.png",
            "test/bad\177del.png",
            "test/bad\001soh.png",
            "test/bad\000nul.png",
            "test/bad\ttab.png",
            "test/still_ok.png",
        ],
        [
            "flutter_test_config.dart",
            "test/a:b/flutter_test_config.dart",
        ],
    )
    asserts.equals(env, ["test/ok.png", "test/still_ok.png"], mixed.test_data)
    asserts.equals(env, ["flutter_test_config.dart"], mixed.test_configs)
    asserts.equals(
        env,
        sorted([
            "test/bad:colon.png",
            "test/bad\\slash.png",
            "test/bad<?>del.png",
            "test/bad<?>soh.png",
            "test/bad<?>nul.png",
            "test/bad<?>tab.png",
            "test/a:b/flutter_test_config.dart",
        ]),
        mixed.unlabelable,
    )
    return unittest.end(env)

partition_test_tree_names_test = unittest.make(_partition_test_tree_names_test_impl)

def _add_project_files_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, ["test/a.png", "test/b.png"], ctx.attr.empty_out)
    asserts.equals(env, ["test/a.png"], ctx.attr.empty_list_out)
    asserts.false(env, ctx.attr.noop_had_data)
    asserts.equals(
        env,
        ["test/a.png", "@@//dart/tests/project_fixture:test/b.png", "test/c.png"],
        ctx.attr.dedup_out,
    )
    asserts.true(env, ctx.attr.sel_matches)
    return unittest.end(env)

_add_project_files_test = unittest.make(
    _add_project_files_test_impl,
    attrs = {
        "dedup_out": attr.string_list(),
        "empty_list_out": attr.string_list(),
        "empty_out": attr.string_list(),
        "noop_had_data": attr.bool(),
        "sel_matches": attr.bool(),
    },
)

def add_project_files_test(name, size = "small"):
    """Tests `add_project_files` loading-phase fast paths and deduplication.

    Args:
      name: Name of the test target.
      size: Bazel test size.
    """
    kw_empty = {}
    add_project_files(kw_empty, "data", ["test/a.png", "test/b.png"])

    kw_empty_list = {"data": []}
    add_project_files(kw_empty_list, "data", ["test/a.png"])

    kw_noop = {}
    add_project_files(kw_noop, "data", [])

    kw_dedup = {"data": ["test/a.png", native.package_relative_label("test/b.png")]}
    add_project_files(kw_dedup, "data", ["test/a.png", "test/b.png", "test/c.png"])

    sel = select({"//conditions:default": ["test/x.png"]})
    kw_sel = {"data": sel}
    add_project_files(kw_sel, "data", ["test/a.png"])

    _add_project_files_test(
        name = name,
        size = size,
        empty_out = kw_empty["data"],
        empty_list_out = kw_empty_list["data"],
        noop_had_data = "data" in kw_noop,
        dedup_out = [str(v) for v in kw_dedup["data"]],
        sel_matches = kw_sel["data"] == sel + ["test/a.png"],
    )
