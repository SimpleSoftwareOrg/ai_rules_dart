"""Unit tests for `//dart/private:platforms.bzl`."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load(
    "//dart/private:platforms.bzl",
    "CROSS_TARGETS",
    "PLATFORMS",
    "TARGET_ONLY_PLATFORMS",
    "TARGET_PLATFORMS",
)
load(":small_suite.bzl", "small_unittest_suite")

visibility(["//dart/..."])

_DART_ARCHES = ["arm", "arm64", "ia32", "riscv32", "riscv64", "x64"]
_DART_OSES = ["linux", "macos", "windows"]

def _platforms_disjoint_union_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.true(env, len(PLATFORMS) > 0, "PLATFORMS must be non-empty")
    for key in TARGET_ONLY_PLATFORMS.keys():
        asserts.false(env, key in PLATFORMS, "%s must not be in both PLATFORMS and TARGET_ONLY_PLATFORMS" % key)
    asserts.equals(
        env,
        len(PLATFORMS) + len(TARGET_ONLY_PLATFORMS),
        len(TARGET_PLATFORMS),
        "TARGET_PLATFORMS must equal PLATFORMS | TARGET_ONLY_PLATFORMS",
    )
    for key in PLATFORMS.keys() + TARGET_ONLY_PLATFORMS.keys():
        asserts.true(env, key in TARGET_PLATFORMS, "%s missing from TARGET_PLATFORMS" % key)
    return unittest.end(env)

def _platforms_metadata_test_impl(ctx):
    env = unittest.begin(ctx)
    for name, meta in TARGET_PLATFORMS.items():
        oses = [c for c in meta.compatible_with if c.startswith("@platforms//os:")]
        cpus = [c for c in meta.compatible_with if c.startswith("@platforms//cpu:")]
        asserts.equals(env, 1, len(oses), "%s needs one os constraint" % name)
        asserts.equals(env, 1, len(cpus), "%s needs one cpu constraint" % name)
        asserts.equals(env, len(meta.compatible_with), len(oses) + len(cpus), "%s has unexpected constraints" % name)
        asserts.true(env, meta.dart_os in _DART_OSES, "%s: invalid dart_os %r" % (name, meta.dart_os))
        asserts.true(env, meta.dart_arch in _DART_ARCHES, "%s: invalid dart_arch %r" % (name, meta.dart_arch))
    return unittest.end(env)

def _cross_targets_valid_test_impl(ctx):
    env = unittest.begin(ctx)
    for host, targets in CROSS_TARGETS.items():
        asserts.true(env, host in PLATFORMS, "CROSS_TARGETS host %s must be in PLATFORMS" % host)
        for target in targets:
            asserts.true(env, target in TARGET_PLATFORMS, "CROSS_TARGETS[%s] target %s missing from TARGET_PLATFORMS" % (host, target))
            asserts.false(env, target == host, "CROSS_TARGETS[%s] must not contain itself" % host)
        asserts.equals(env, len(targets), len({t: True for t in targets}), "CROSS_TARGETS[%s] has duplicates" % host)
    return unittest.end(env)

_platforms_disjoint_union_test = unittest.make(_platforms_disjoint_union_test_impl)
_platforms_metadata_test = unittest.make(_platforms_metadata_test_impl)
_cross_targets_valid_test = unittest.make(_cross_targets_valid_test_impl)

def platforms_test_suite(name):
    """Registers unit tests for `//dart/private:platforms.bzl`.

    Args:
      name: Aggregating `test_suite` target name.
    """
    small_unittest_suite(
        name,
        _platforms_disjoint_union_test,
        _platforms_metadata_test,
        _cross_targets_valid_test,
    )
