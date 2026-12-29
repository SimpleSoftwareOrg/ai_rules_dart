"""Tests for the `dart_analyze` aspect on a test group: it checks the members, and each once."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("//dart/private:dart_analyze_aspect.bzl", "dart_analyze")

visibility(["//dart/..."])

_CHECKS = ["dart_analyze", "dart_format"]

def _checks_of(target, name):
    groups = target[OutputGroupInfo] if OutputGroupInfo in target else None
    return getattr(groups, name).to_list() if groups != None and hasattr(groups, name) else []

def _group_checks_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    for name in _CHECKS:
        # The same files, not files of the same kind: a member named beside its group is checked once.
        expected = [f for member in ctx.attr.members for f in _checks_of(member, name)]
        asserts.equals(env, sorted(expected), sorted(_checks_of(target, name)), "%s of %s" % (name, target.label))
        asserts.equals(env, ctx.attr.expected_checks, len(expected), "%s has %s checks" % (target.label, name))
    return analysistest.end(env)

group_checks_test = analysistest.make(
    _group_checks_test_impl,
    attrs = {
        "expected_checks": attr.int(
            doc = "How many files each check has.",
            mandatory = True,
        ),
        "members": attr.label_list(
            doc = "The targets whose checks the target under test must have, and no others.",
            aspects = [dart_analyze],
        ),
    },
    extra_target_under_test_aspects = [dart_analyze],
)

# Another rule with a `tests` attribute: its tests are not the build's to check.
tests_holder = rule(
    implementation = lambda _ctx: [],
    attrs = {"tests": attr.label_list(doc = "Targets the aspect must not check.")},
    doc = "Holds targets in `tests` without being a test group.",
)
