"""Analysis and behavioral tests for the `pub_lock_test` rule."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("//dart/pub:defs.bzl", "pub_lock_test")

visibility(["//dart/..."])

def _config_env_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    run_env = target[RunEnvironmentInfo].environment
    asserts.true(
        env,
        "PUB_LOCK_TEST_CONFIG" in run_env,
        "pub_lock_test sets PUB_LOCK_TEST_CONFIG in RunEnvironmentInfo",
    )
    runfiles_paths = [f.short_path for f in target[DefaultInfo].default_runfiles.files.to_list()]
    for expected in ctx.attr.expected_runfiles:
        asserts.true(
            env,
            any([expected in p for p in runfiles_paths]),
            "expected %r in runfiles %r" % (expected, runfiles_paths),
        )
    return analysistest.end(env)

_config_env_test = analysistest.make(
    _config_env_test_impl,
    attrs = {
        "expected_runfiles": attr.string_list(
            default = [],
            doc = "Substrings expected in the target's default runfiles short_paths.",
        ),
    },
    doc = "Verifies `pub_lock_test` sets `PUB_LOCK_TEST_CONFIG` and stages its YAML inputs in runfiles.",
)

def _failure_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, ctx.attr.expected_error)
    return analysistest.end(env)

_failure_test = analysistest.make(
    _failure_test_impl,
    expect_failure = True,
    attrs = {
        "expected_error": attr.string(
            mandatory = True,
            doc = "Substring expected in the analysis failure message.",
        ),
    },
    doc = "Verifies `pub_lock_test` fails analysis with the expected message on invalid override attributes.",
)

def pub_lock_test_test_suite(name):
    """Declares analysis and execution tests for `pub_lock_test`.

    Args:
        name: Name of the generated `test_suite`.
    """
    pub_lock_test(
        name = "fixture_overrides_via_data_test",
        lock = "pub_lock_fixture/pubspec.lock",
        pubspec = "pub_lock_fixture/pubspec.yaml",
        workspace_members = ["pub_lock_fixture/member/pubspec.yaml"],
        data = ["pub_lock_fixture/pubspec_overrides.yaml"],
        tags = ["block-network"],
    )

    pub_lock_test(
        name = "fixture_overrides_via_attr_test",
        lock = "pub_lock_fixture/pubspec.lock",
        pubspec = "pub_lock_fixture/pubspec.yaml",
        workspace_members = ["pub_lock_fixture/member/pubspec.yaml"],
        overrides = "pub_lock_fixture/pubspec_overrides.yaml",
        tags = ["block-network"],
    )

    _config_env_test(
        name = "pub_lock_test_data_runfiles_test",
        target_under_test = ":fixture_overrides_via_data_test",
        expected_runfiles = [
            "pub_lock_fixture/pubspec.lock",
            "pub_lock_fixture/pubspec.yaml",
            "pub_lock_fixture/member/pubspec.yaml",
            "pub_lock_fixture/pubspec_overrides.yaml",
            "pub_lock_test.json",
        ],
    )

    pub_lock_test(
        name = "unmatched_override_subject",
        lock = "pub_lock_fixture/pubspec.lock",
        pubspec = "pub_lock_fixture/pubspec.yaml",
        data = ["pub_lock_fixture/pubspec_overrides.yaml"],
        workspace_members = [],
        # Notice pubspec.yaml is in pub_lock_fixture/, so pubspec_overrides.yaml
        # matches it; place a different pubspec to trigger unmatched override:
        tags = ["manual"],
    )

    pub_lock_test(
        name = "unmatched_override_other_dir_subject",
        lock = "pub_lock_fixture/pubspec.lock",
        pubspec = "pub_lock_fixture/member/pubspec.yaml",
        data = ["pub_lock_fixture/pubspec_overrides.yaml"],
        tags = ["manual"],
    )

    _failure_test(
        name = "pub_lock_test_unmatched_override_test",
        target_under_test = ":unmatched_override_other_dir_subject",
        expected_error = "is not beside `pubspec` or any `workspace_members` pubspec.yaml",
    )

    native.test_suite(
        name = name,
        tests = [
            ":fixture_overrides_via_data_test",
            ":fixture_overrides_via_attr_test",
            ":pub_lock_test_data_runfiles_test",
            ":pub_lock_test_unmatched_override_test",
        ],
    )
