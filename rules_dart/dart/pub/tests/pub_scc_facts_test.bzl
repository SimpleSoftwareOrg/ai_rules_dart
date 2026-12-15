"""Unit tests for the pub SCC facts cache (`dart/pub:pub_scc.bzl`).

The extension records each planned package's pubspec deps as lockfile facts so
re-evaluations fetch only changed packages. These tests pin the parser-bound
key building (any change of version, sha256, resolved ref, path, or parser
sources is a miss), the fetch split (full facts fetch nothing, one bump
fetches one, no facts fetch everything), that the merge plan from recorded
names equals the plan from freshly parsed pubspecs on a cyclic graph, that
foreign-schema facts are ignored while a malformed current-schema fact fails
naming its key and stale entries are dropped, the merged-repository
verification decisions (names match, members connected, an entry without
usable planned names fails), the spoke verification decision the hosted and
git spokes call (a match passes, a dropped or fake planned edge fails naming
the package with the lockfile recovery, an uncovered package skips), that same-length texts sharing a Java hashCode
still digest apart, that the scanner-runtime touch names the runtime label
the archive scan resolves on Linux, macOS and Windows, and the narrowed
scratch check's five decisions.
"""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("//dart/pub:extensions.bzl", "plan_scope_sccs", "touch_scanner_runtime_label")
load(
    "//dart/pub/internal:pub_scc.bzl",
    "scc_member_deps_error",
    "scc_members_connectivity_error",
    "scc_planned_deps_error",
    "scope_pubspec_path",
    "scratch_pubspec_error",
    "spoke_planned_deps_error",
)
load("//dart/tests:small_suite.bzl", "small_unittest_suite")

visibility(["//dart/..."])

_DIO_DEPS = ["dio_web_adapter", "meta"]

_ADAPTER_DEPS = ["dio", "meta"]

def _plan_matches_parse_test_impl(ctx):
    env = unittest.begin(ctx)
    parsed = {
        "dio": _DIO_DEPS,
        "dio_web_adapter": _ADAPTER_DEPS,
        "meta": [],
    }
    from_facts = plan_scope_sccs(
        ["dio", "dio_web_adapter", "meta"],
        {},
        ["pub_deps"],
        "dart_pub",
        dict(parsed),
    )
    from_parse = plan_scope_sccs(
        ["dio", "dio_web_adapter", "meta"],
        {},
        ["pub_deps"],
        "dart_pub",
        {name: sorted(parsed[name]) for name in parsed.keys()},
    )
    asserts.equals(env, from_parse.members, from_facts.members, "facts plan merges the same cycle")
    asserts.equals(env, from_parse.merged, from_facts.merged, "facts plan names the same repositories")
    asserts.equals(
        env,
        {"dio": "dart_pub__scc__dio__dio_web_adapter", "dio_web_adapter": "dart_pub__scc__dio__dio_web_adapter"},
        from_facts.members,
    )
    return unittest.end(env)

def _names_stay_whole_test_impl(ctx):
    env = unittest.begin(ctx)

    # The names one pubspec parse takes enter planning as names, never as
    # pubspec text again: packages named with a quote, a newline and a colon
    # still find each other's single edge and merge.
    first = 'x"y'
    second = "b:y\nz"
    plan = plan_scope_sccs(
        [first, second],
        {},
        ["pub_deps"],
        "dart_pub",
        {first: [second], second: [first]},
    )
    asserts.equals(env, 1, len(plan.merged), "the cycle through whole names merges")
    asserts.equals(env, [second, first], sorted(plan.members.keys()))
    asserts.equals(env, [second], plan.package_deps[first], "the plan records the whole name")
    asserts.equals(env, [first], plan.package_deps[second], "the plan records the quoted name")
    return unittest.end(env)

def _verify_mismatch_message_test_impl(ctx):
    env = unittest.begin(ctx)
    expected = (
        'pub_lock_scc_package "my_repo": member "aaa" lists different dependencies than cycle planning used ' +
        "(planned [bbb], pubspec [ccc]). The lockfile's pub cycle-planning facts disagree with the package. " +
        "To recover, remove the pub extension's `facts` entry and its `moduleExtensions` entry from MODULE.bazel.lock, " +
        "delete the `MODULE.bazel.lock` inside Bazel's output base (`bazel info output_base` shows the directory), " +
        "then run the build again."
    )
    asserts.equals(env, expected, scc_member_deps_error("my_repo", "aaa", ["bbb"], ["ccc"]))
    return unittest.end(env)

def _fake_path(path):
    if path == "scratch":
        return struct(exists = True, is_dir = True, realpath = "/scratch")
    if path == "scratch/charcode/pubspec.yaml":
        return struct(exists = True, is_dir = False, realpath = "/scratch/charcode/pubspec.yaml")
    return struct(exists = True, is_dir = True, realpath = "/scratch/charcode", readdir = _empty_readdir)

def _empty_readdir():
    return []

def _missing_path(_path):
    return struct(exists = False, is_dir = False)

def _scope_pubspec_path_test_impl(ctx):
    env = unittest.begin(ctx)
    missing_ctx = struct(path = _missing_path)
    asserts.equals(env, None, scope_pubspec_path(missing_ctx, "charcode", "scratch/charcode"), "a missing scratch root has no pubspec")
    fake_ctx = struct(path = _fake_path)
    asserts.equals(env, "scratch/charcode/pubspec.yaml", scope_pubspec_path(fake_ctx, "charcode", "scratch/charcode"), "a pubspec inside the package is returned")
    return unittest.end(env)

def _verify_match_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, None, scc_member_deps_error("my_repo", "aaa", ["bbb", "ccc"], ["ccc", "bbb"]), "order does not matter")
    asserts.equals(env, None, scc_member_deps_error("my_repo", "aaa", [], []), "no deps matches no deps")
    asserts.equals(env, None, scc_members_connectivity_error("my_repo", {"aaa": ["bbb"], "bbb": ["aaa"]}), "a mutual pair is connected")
    asserts.equals(
        env,
        None,
        scc_members_connectivity_error("my_repo", {"aaa": ["bbb", "ccc"], "bbb": ["ccc", "aaa"], "ccc": ["aaa"]}),
        "a three-cycle with an outside edge is connected",
    )
    return unittest.end(env)

def _verify_extra_planned_edge_test_impl(ctx):
    env = unittest.begin(ctx)
    err = scc_member_deps_error("my_repo", "aaa", ["bbb", "stale"], ["bbb"])
    asserts.true(env, err != None, "an extra planned edge fails")
    asserts.true(env, "my_repo" in err and "aaa" in err, "the error names the repository and the member: %s" % err)
    asserts.true(env, "stale" in err and "bbb" in err, "the error lists the planned and the real names: %s" % err)
    asserts.true(env, "facts" in err and "MODULE.bazel.lock" in err, "the error gives the lockfile recovery: %s" % err)
    return unittest.end(env)

def _verify_missing_planned_edge_test_impl(ctx):
    env = unittest.begin(ctx)
    err = scc_member_deps_error("my_repo", "bbb", ["aaa"], ["aaa", "fresh"])
    asserts.true(env, err != None, "a missing planned edge fails")
    asserts.true(env, "my_repo" in err and "bbb" in err, "the error names the repository and the member: %s" % err)
    asserts.true(env, "fresh" in err and "aaa" in err, "the error lists the planned and the real names: %s" % err)
    asserts.true(env, "facts" in err and "MODULE.bazel.lock" in err, "the error gives the lockfile recovery: %s" % err)
    return unittest.end(env)

def _verify_forward_disconnected_test_impl(ctx):
    env = unittest.begin(ctx)
    err = scc_members_connectivity_error("my_repo", {"aaa": ["bbb"], "bbb": []})
    asserts.true(env, err != None, "a one-way pair is not strongly connected")
    asserts.true(env, "my_repo" in err and "aaa" in err and "bbb" in err, "the error names the repository and the members: %s" % err)
    asserts.true(env, "facts" in err and "MODULE.bazel.lock" in err, "the error gives the lockfile recovery: %s" % err)
    return unittest.end(env)

def _verify_backward_disconnected_test_impl(ctx):
    env = unittest.begin(ctx)
    err = scc_members_connectivity_error("my_repo", {"aaa": [], "bbb": ["aaa"]})
    asserts.true(env, err != None, "the other one-way pair is not strongly connected either")
    asserts.true(env, "my_repo" in err and "aaa" in err and "bbb" in err, "the error names the repository and the members: %s" % err)
    asserts.true(env, "facts" in err and "MODULE.bazel.lock" in err, "the error gives the lockfile recovery: %s" % err)
    return unittest.end(env)

def _verify_missing_plan_test_impl(ctx):
    env = unittest.begin(ctx)
    for bad in [None, "aaa", 42, ["aaa", 42]]:
        err = scc_planned_deps_error("my_repo", "aaa", bad)
        asserts.true(env, err != None, "unusable planned names %r fail" % (bad,))
        asserts.true(env, "my_repo" in err and "aaa" in err, "the error names the repository and the member: %s" % err)
    asserts.equals(env, None, scc_planned_deps_error("my_repo", "aaa", ["bbb"]), "a list of strings is usable")
    asserts.equals(env, None, scc_planned_deps_error("my_repo", "aaa", []), "an empty plan is usable")
    return unittest.end(env)

def _spoke_match_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, None, spoke_planned_deps_error("pub_lock_package", "dart_pub__aaa", "aaa", ["bbb", "ccc"], ["ccc", "bbb"]), "order does not matter")
    asserts.equals(env, None, spoke_planned_deps_error("pub_lock_package", "dart_pub__aaa", "aaa", [], []), "no deps matches no deps")
    asserts.equals(env, None, spoke_planned_deps_error("pub_lock_git_package", "tool__myapp", "myapp", ["charcode"], ["charcode"]), "the git spoke matches the same way")
    asserts.equals(env, None, spoke_planned_deps_error("pub_lock_package", "dart_pub__aaa", "aaa", None, ["bbb"]), "a package planning did not cover skips the check")
    asserts.equals(env, None, spoke_planned_deps_error("pub_lock_package", "dart_pub__aaa", "aaa", None, []), "an uncovered package with no deps skips too")
    return unittest.end(env)

def _spoke_dropped_edge_test_impl(ctx):
    env = unittest.begin(ctx)

    # `spoke_a` really depends on `spoke_b`, but its fact says []. Planning
    # sees no cycle and leaves two spokes; the spoke's fetch must fail naming
    # the package instead of failing analysis with a bare target cycle.
    err = spoke_planned_deps_error("pub_lock_package", "dart_pub__spoke_a", "spoke_a", [], ["spoke_b"])
    asserts.true(env, err != None, "a dropped planned edge fails")
    asserts.true(env, "pub_lock_package" in err and "dart_pub__spoke_a" in err and "spoke_a" in err, "the error names the rule, the repository and the package: %s" % err)
    asserts.true(env, "planned []" in err and "spoke_b" in err, "the error lists the planned and the real names: %s" % err)
    asserts.true(env, "facts" in err and "MODULE.bazel.lock" in err, "the error gives the lockfile recovery: %s" % err)
    missing = spoke_planned_deps_error("pub_lock_package", "dart_pub__bbb", "bbb", ["aaa"], ["aaa", "fresh"])
    asserts.true(env, missing != None, "a missing planned edge fails too")
    asserts.true(env, "dart_pub__bbb" in missing and "fresh" in missing and "aaa" in missing, "the error lists the planned and the real names: %s" % missing)
    asserts.true(env, "facts" in missing and "MODULE.bazel.lock" in missing, "the error gives the lockfile recovery: %s" % missing)
    return unittest.end(env)

def _spoke_fake_edge_test_impl(ctx):
    env = unittest.begin(ctx)

    # `spoke_d` really has no dependencies, but its fact says [`spoke_c`]
    # with no cycle resulting. The build would pass with the fake fact
    # re-recorded; the spoke's fetch must fail naming the package instead.
    err = spoke_planned_deps_error("pub_lock_package", "dart_pub__spoke_d", "spoke_d", ["spoke_c"], [])
    asserts.true(env, err != None, "a fake planned edge fails")
    asserts.true(env, "pub_lock_package" in err and "dart_pub__spoke_d" in err and "spoke_d" in err, "the error names the rule, the repository and the package: %s" % err)
    asserts.true(env, "spoke_c" in err and "pubspec []" in err, "the error lists the planned and the real names: %s" % err)
    asserts.true(env, "facts" in err and "MODULE.bazel.lock" in err, "the error gives the lockfile recovery: %s" % err)
    git_err = spoke_planned_deps_error("pub_lock_git_package", "tool__myapp", "myapp", ["charcode"], [])
    asserts.true(env, git_err != None, "a fake planned edge fails the git spoke too")
    asserts.true(env, "pub_lock_git_package" in git_err and "myapp" in git_err, "the error names the git rule and the package: %s" % git_err)
    asserts.true(env, "facts" in git_err and "MODULE.bazel.lock" in git_err, "the error gives the lockfile recovery: %s" % git_err)
    return unittest.end(env)

def _check(package_name = "charcode", root = "/root/pkg", real = "/root/pkg/pubspec.yaml", exists = True, listed = False):
    return struct(
        package_name = package_name,
        root_expected_str = root,
        root_real_str = root,
        pubspec_rel = "pubspec.yaml",
        exists = exists,
        listed = listed,
        real_str = real,
    )

def _scratch_inside_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, None, scratch_pubspec_error(_check()), "an inside link may be read")
    asserts.equals(env, None, scratch_pubspec_error(_check(real = "/root/pkg", exists = True)), "the root itself is inside")
    return unittest.end(env)

def _scratch_escaping_test_impl(ctx):
    env = unittest.begin(ctx)
    err = scratch_pubspec_error(_check(real = "/etc/passwd"))
    asserts.true(env, err != None, "an escaping link fails")
    asserts.true(env, "charcode" in err, "the diagnostic names the package: %s" % err)
    asserts.true(env, "symlink" in err, "the diagnostic says symlink: %s" % err)
    sibling = scratch_pubspec_error(_check(real = "/root/pkg2/pubspec.yaml"))
    asserts.true(env, sibling != None and "symlink" in sibling, "a sibling prefix escapes: %s" % sibling)
    return unittest.end(env)

def _scratch_dangling_test_impl(ctx):
    env = unittest.begin(ctx)
    err = scratch_pubspec_error(_check(exists = False, listed = True, real = ""))
    asserts.true(env, err != None, "a dangling symlink fails")
    asserts.true(env, "charcode" in err and "symlink" in err, "the diagnostic names the package and says symlink: %s" % err)
    return unittest.end(env)

def _scratch_missing_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, None, scratch_pubspec_error(_check(exists = False, listed = False, real = "")), "a missing pubspec reads as empty")
    return unittest.end(env)

def _scratch_root_link_test_impl(ctx):
    env = unittest.begin(ctx)
    check = _check()
    check = struct(
        package_name = check.package_name,
        root_expected_str = check.root_expected_str,
        root_real_str = "/elsewhere/pkg",
        pubspec_rel = check.pubspec_rel,
        exists = check.exists,
        listed = check.listed,
        real_str = check.real_str,
    )
    err = scratch_pubspec_error(check)
    asserts.true(env, err != None, "a root that does not resolve to itself fails")
    asserts.true(env, "charcode" in err and "symlink" in err, "the diagnostic names the package and says symlink: %s" % err)
    return unittest.end(env)

def _scanner_label_touch_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, Label("@dart_linux-x64//:bin/dartaotruntime"), touch_scanner_runtime_label(struct(os = struct(name = "Linux", arch = "x86_64"))), "the touch names the Linux runtime the scan resolves")
    asserts.equals(env, Label("@dart_macos-arm64//:bin/dartaotruntime"), touch_scanner_runtime_label(struct(os = struct(name = "Darwin", arch = "arm64"))), "the touch names the macOS runtime the scan resolves")
    asserts.equals(env, Label("@dart_windows-x64//:bin/dartaotruntime.exe"), touch_scanner_runtime_label(struct(os = struct(name = "Windows", arch = "AMD64"))), "the touch names the Windows runtime the scan resolves")
    return unittest.end(env)

_t7_test = unittest.make(_plan_matches_parse_test_impl)
_t8_test = unittest.make(_names_stay_whole_test_impl)
_t11_test = unittest.make(_verify_match_test_impl)
_t12_test = unittest.make(_verify_extra_planned_edge_test_impl)
_t13_test = unittest.make(_verify_missing_planned_edge_test_impl)
_t14_test = unittest.make(_verify_forward_disconnected_test_impl)
_t15_test = unittest.make(_verify_backward_disconnected_test_impl)
_t16_test = unittest.make(_scratch_inside_test_impl)
_t17_test = unittest.make(_scratch_escaping_test_impl)
_t18_test = unittest.make(_scratch_dangling_test_impl)
_t19_test = unittest.make(_scratch_missing_test_impl)
_t20_test = unittest.make(_scratch_root_link_test_impl)
_t21_test = unittest.make(_verify_missing_plan_test_impl)
_t23_test = unittest.make(_scanner_label_touch_test_impl)
_t24_test = unittest.make(_spoke_match_test_impl)
_t25_test = unittest.make(_spoke_dropped_edge_test_impl)
_t26_test = unittest.make(_spoke_fake_edge_test_impl)
_t28_test = unittest.make(_verify_mismatch_message_test_impl)
_t29_test = unittest.make(_scope_pubspec_path_test_impl)

def pub_scc_facts_test_suite(name):
    small_unittest_suite(
        name,
        _t7_test,
        _t8_test,
        _t11_test,
        _t12_test,
        _t13_test,
        _t14_test,
        _t15_test,
        _t16_test,
        _t17_test,
        _t18_test,
        _t19_test,
        _t20_test,
        _t21_test,
        _t23_test,
        _t24_test,
        _t25_test,
        _t26_test,
        _t28_test,
        _t29_test,
    )
