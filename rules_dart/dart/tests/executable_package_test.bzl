"""Tests for the package an executable may state (`executable_package.bzl`).

Two kinds. `package_config_probe_test` reads the `package_config.json` an
executable writes — the compile's for a VM target, the staged one for a web
target — and its `DartAnalyzableInfo`, which analysis and the format check
read. `executable_package_refused_test` pins each contradiction the rules
refuse, by the message that names it.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//dart:providers.bzl", "DartAnalyzableInfo", "DartInfo")
load("//dart/private:closure_facts.bzl", "closure_facts")
load("//dart/private:common.bzl", "merge_package_records", "own_package_record")
load(
    "//dart/private:executable_package.bzl",
    "EXECUTABLE_PACKAGE_ATTRS",
    "executable_has_package",
    "executable_hook_error",
    "executable_package",
    "executable_package_error",
    "executable_package_set",
    "executable_packages",
    "stated_clean_closure",
)
load("//dart/private:test_package_roots.bzl", "write_package_roots")
load(":small_suite.bzl", "small_unittest_suite")

visibility(["//dart/..."])

def _package_config_probe_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)

    # A web target stages a `package_config.json`, which the stated package's
    # language version reaches. A VM target compiles through per-module
    # compiles, which write none: what reaches them is the package record
    # checked below, which analysis and the format check read.
    content = None
    for action in analysistest.target_actions(env):
        for out in action.outputs.to_list():
            if out.basename.endswith("package_config.json"):
                content = action.content
    if content == None:
        asserts.true(env, not ctx.attr.config_written, "expected a package_config.json write action")
    else:
        for expected in ctx.attr.expected:
            asserts.true(
                env,
                expected in content,
                "expected `%s` in the package_config:\n%s" % (expected, content),
            )
        for unexpected in ctx.attr.unexpected:
            asserts.false(
                env,
                unexpected in content,
                "did not expect `%s` in the package_config:\n%s" % (unexpected, content),
            )

    record = own_package_record(target[DartAnalyzableInfo].dart_info)
    if ctx.attr.expected_package_name:
        asserts.true(env, record != None, "expected the executable to carry its own package record")
        if record != None:
            asserts.equals(env, ctx.attr.expected_package_name, record.package_name)
            asserts.equals(env, ctx.attr.expected_language_version, record.language_version)
    else:
        asserts.equals(env, None, record, "an executable stating no package must carry none")
    return analysistest.end(env)

# Which package record an executable's `DartAnalyzableInfo` carries (none when
# `expected_package_name` is empty), and, for a target that stages a
# `package_config.json`, what that config says.
package_config_probe_test = analysistest.make(
    _package_config_probe_test_impl,
    attrs = {
        "config_written": attr.bool(doc = "Whether the target writes a `package_config.json` of its own (a web target does; a VM target compiles per module)."),
        "expected": attr.string_list(),
        "unexpected": attr.string_list(),
        "expected_package_name": attr.string(),
        "expected_language_version": attr.string(),
    },
)

def _executable_package_refused_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, ctx.attr.message)
    return analysistest.end(env)

# An executable whose stated package contradicts its deps, and the error that
# says so.
executable_package_refused_test = analysistest.make(
    _executable_package_refused_test_impl,
    attrs = {"message": attr.string(mandatory = True)},
    expect_failure = True,
)

_ExecPkgProbeInfo = provider(
    doc = "Records the `executable_package` resolution details of a probe target.",
    fields = {
        "kept_clean": "bool: Whether `own.closure != None`.",
        "packages_none": "bool: Whether `own.packages == None`.",
        "record": "DartPackageInfo or None.",
        "packages": "list[DartPackageInfo].",
        "package_set": "list[DartPackageInfo].",
        "has_own": "bool.",
        "has_dep": "bool.",
        "has_missing": "bool.",
        "hook_error": "str or None.",
        "merged_expected": "list[DartPackageInfo].",
    },
)

def _executable_package_closure_probe_impl(ctx):
    own_srcs = [ctx.file.main] + ctx.files.srcs
    own = executable_package(ctx, own_srcs)
    pkg_set = executable_package_set(own)
    pkg_set_list = pkg_set.to_list() if type(pkg_set) == "depset" else list(pkg_set)
    dep_packages = depset(transitive = [dep[DartInfo].transitive_packages for dep in ctx.attr.deps]).to_list()
    merged_expected = merge_package_records(([own.record] if own.record != None else []) + dep_packages)
    return [
        _ExecPkgProbeInfo(
            kept_clean = own.closure != None,
            packages_none = own.packages == None,
            record = own.record,
            packages = executable_packages(own),
            package_set = pkg_set_list,
            has_own = executable_has_package(own, own.record.package_name) if own.record != None else False,
            has_dep = executable_has_package(own, ctx.attr.check_dep_pkg) if ctx.attr.check_dep_pkg else False,
            has_missing = executable_has_package(own, "__absent_pkg__"),
            hook_error = executable_hook_error(ctx.label, own),
            merged_expected = merged_expected,
        ),
        own.analyzable,
    ]

executable_package_closure_probe = rule(
    implementation = _executable_package_closure_probe_impl,
    attrs = EXECUTABLE_PACKAGE_ATTRS | {
        "main": attr.label(allow_single_file = [".dart"], mandatory = True),
        "srcs": attr.label_list(allow_files = [".dart"]),
        "deps": attr.label_list(providers = [DartInfo]),
        "check_dep_pkg": attr.string(),
    },
)

def _executable_package_clean_closure_test_impl(ctx):
    env = analysistest.begin(ctx)
    info = analysistest.target_under_test(env)[_ExecPkgProbeInfo]
    asserts.equals(env, ctx.attr.expect_clean, info.kept_clean, "own.closure != None")
    asserts.equals(env, ctx.attr.expect_clean, info.packages_none, "own.packages == None when clean")
    asserts.true(env, info.record != None, "expected own.record")
    if info.record != None:
        asserts.equals(env, ctx.attr.expected_package_name, info.record.package_name)
        asserts.equals(env, ctx.attr.expected_language_version, info.record.language_version)
        asserts.true(env, info.has_own, "executable_has_package finds own stated package")
    if ctx.attr.check_dep_pkg:
        asserts.true(env, info.has_dep, "executable_has_package finds dep package %s" % ctx.attr.check_dep_pkg)
    asserts.false(env, info.has_missing, "executable_has_package returns False for absent package")
    asserts.equals(env, None, info.hook_error)
    asserts.equals(
        env,
        [(p.package_name, p.lib_root, p.language_version) for p in info.merged_expected],
        [(p.package_name, p.lib_root, p.language_version) for p in info.packages],
        "executable_packages(own) matches merge_package_records",
    )
    asserts.true(env, len(info.package_set) >= 1, "executable_package_set is non-empty")
    if info.package_set and info.record != None:
        asserts.equals(
            env,
            (info.record.package_name, info.record.lib_root, info.record.language_version),
            (info.package_set[0].package_name, info.package_set[0].lib_root, info.package_set[0].language_version),
            "executable_package_set puts own.record first",
        )
    return analysistest.end(env)

executable_package_clean_closure_test = analysistest.make(
    _executable_package_clean_closure_test_impl,
    attrs = {
        "expect_clean": attr.bool(default = True),
        "expected_package_name": attr.string(mandatory = True),
        "expected_language_version": attr.string(default = ""),
        "check_dep_pkg": attr.string(default = ""),
    },
)

def _request_argv(actions, action):
    """The request of a module compile: its `argv`, followed by the lines of its `--closure-file`."""
    argv = action.argv
    if "--closure-file" not in argv:
        return argv
    path = argv[argv.index("--closure-file") + 1]
    for a in actions:
        if a.content != None and [f for f in a.outputs.to_list() if f.path == path]:
            return argv + a.content.split("\n")
    fail("no action writes %s" % path)

def _stated_package_actions_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    if ctx.attr.check_analyzable:
        record = own_package_record(target[DartAnalyzableInfo].dart_info)
        asserts.true(env, record != None, "expected DartAnalyzableInfo to carry own package record")
        if record != None:
            asserts.equals(env, ctx.attr.expected_package_name, record.package_name)
            asserts.equals(env, ctx.attr.expected_language_version, record.language_version)

    actions = analysistest.target_actions(env)
    if ctx.attr.expect_modular_record:
        kernel_actions = [
            a
            for a in actions
            if a.mnemonic == "DartKernel" and any([out.basename.endswith(".entry.kmod") for out in a.outputs.to_list()])
        ]
        asserts.equals(env, 1, len(kernel_actions), "expected one DartKernel entry action")
        if kernel_actions:
            argv = kernel_actions[0].argv
            records = [argv[i + 1] for i in range(len(argv) - 1) if argv[i] == "--record"]
            asserts.true(env, len(records) >= 1, "expected --record arguments on DartKernel")
            if records:
                asserts.equals(
                    env,
                    ctx.attr.expect_modular_record,
                    records[0],
                    "own stated package record must appear first in DartKernel --record args",
                )
            full_argv = _request_argv(actions, kernel_actions[0])
            full_records = [full_argv[i + 1] for i in range(len(full_argv) - 1) if full_argv[i] == "--record"]
            for want in ctx.attr.expected_dep_records:
                asserts.true(env, want in full_records, "expected %s in DartKernel --record args: %s" % (want, full_records))
    if ctx.attr.expect_package_roots_line:
        root_actions = [
            a
            for a in actions
            if any([out.basename.endswith(".package_roots") for out in a.outputs.to_list()])
        ]
        asserts.equals(env, 1, len(root_actions), "expected one .package_roots write action")
    if ctx.attr.expected_config_entries:
        contents = [
            a.content
            for a in actions
            if any([
                out.basename.endswith("package_config.json") and not out.basename.endswith(".jit_package_config.json")
                for out in a.outputs.to_list()
            ])
        ]
        asserts.equals(env, 1, len(contents), "expected one package_config.json write action")
        if contents:
            for entry in ctx.attr.expected_config_entries:
                asserts.true(
                    env,
                    entry in contents[0],
                    "expected %r in package_config.json:\n%s" % (entry, contents[0]),
                )
    return analysistest.end(env)

stated_package_actions_test = analysistest.make(
    _stated_package_actions_test_impl,
    attrs = {
        "check_analyzable": attr.bool(default = True),
        "expected_package_name": attr.string(mandatory = True),
        "expected_language_version": attr.string(default = ""),
        "expect_modular_record": attr.string(default = ""),
        "expected_dep_records": attr.string_list(),
        "expect_package_roots_line": attr.string(default = ""),
        "expected_config_entries": attr.string_list(),
    },
)

def _fake_pkg(name, root, lv = ""):
    return struct(package_name = name, lib_root = root, language_version = lv)

def _error_parity_test_impl(ctx):
    env = unittest.begin(ctx)
    own = _fake_pkg("my_pkg", "pkgs/app", "3.8")
    reached = lambda r: "//dep:" + r.package_name

    # 1. Own file outside stated package root.
    err_outside = executable_package_error(
        "//pkgs/app:bin",
        own,
        "`package_name = \"my_pkg\"`",
        ["pkgs/other/main.dart"],
        [],
        reached,
    )
    asserts.true(env, err_outside != None and "outside that directory" in err_outside, str(err_outside))

    # 2. Same name in deps at another root.
    err_name = executable_package_error(
        "//pkgs/app:bin",
        own,
        "`package_name = \"my_pkg\"`",
        ["pkgs/app/main.dart"],
        [_fake_pkg("my_pkg", "pkgs/elsewhere", "3.8")],
        reached,
    )
    asserts.true(env, err_name != None and "supplies package \"my_pkg\" rooted at `pkgs/elsewhere`" in err_name, str(err_name))

    # 3. Same root in deps under another name (default and from_pubspec).
    err_root = executable_package_error(
        "//pkgs/app:bin",
        own,
        "`package_name = \"my_pkg\"`",
        ["pkgs/app/main.dart"],
        [_fake_pkg("other_pkg", "pkgs/app", "3.8")],
        reached,
    )
    asserts.true(env, err_root != None and "declares the same directory `pkgs/app` as package \"other_pkg\"" in err_root, str(err_root))
    err_root_pub = executable_package_error(
        "//pkgs/app:bin",
        own,
        "the macro's default from pubspec.yaml",
        ["pkgs/app/main.dart"],
        [_fake_pkg("other_pkg", "pkgs/app", "3.8")],
        reached,
        from_pubspec = True,
    )
    asserts.true(env, err_root_pub != None and "its directory's pubspec.yaml states" in err_root_pub, str(err_root_pub))

    # 4. Same package, different language_version (including silent dep and silent exec).
    err_lv = executable_package_error(
        "//pkgs/app:bin",
        own,
        "`language_version = \"3.8\"`",
        ["pkgs/app/main.dart"],
        [_fake_pkg("my_pkg", "pkgs/app", "3.7")],
        reached,
    )
    asserts.true(env, err_lv != None and "at language version 3.8" in err_lv and "states 3.7" in err_lv, str(err_lv))
    err_silent_exec = executable_package_error(
        "//pkgs/app:bin",
        _fake_pkg("my_pkg", "pkgs/app", ""),
        "`package_name = \"my_pkg\"`",
        ["pkgs/app/main.dart"],
        [_fake_pkg("my_pkg", "pkgs/app", "3.8")],
        reached,
    )
    asserts.true(env, err_silent_exec != None and "at language version none" in err_silent_exec and "states 3.8" in err_silent_exec, str(err_silent_exec))
    err_lv_pub = executable_package_error(
        "//pkgs/app:bin",
        own,
        "the macro's default from pubspec.yaml",
        ["pkgs/app/main.dart"],
        [_fake_pkg("my_pkg", "pkgs/app", "3.7")],
        reached,
        from_pubspec = True,
    )
    asserts.true(env, err_lv_pub != None and "pubspec.yaml gives" in err_lv_pub, str(err_lv_pub))

    # 5. Own file inside a deeper dep package root.
    err_nested = executable_package_error(
        "//pkgs/app:bin",
        own,
        "`package_name = \"my_pkg\"`",
        ["pkgs/app/sub/main.dart"],
        [_fake_pkg("sub_pkg", "pkgs/app/sub", "3.8")],
        reached,
    )
    asserts.true(env, err_nested != None and "lies inside package \"sub_pkg\"" in err_nested, str(err_nested))

    # Legal cases: matching dep record, absent package, outer nested container.
    asserts.equals(
        env,
        None,
        executable_package_error(
            "//pkgs/app:bin",
            own,
            "`package = //pkgs/app:meta`",
            ["pkgs/app/bin/main.dart"],
            [_fake_pkg("my_pkg", "pkgs/app", "3.8"), _fake_pkg("outer", "pkgs", "3.9")],
            reached,
        ),
    )
    return unittest.end(env)

def _package_roots_uniquify_test_impl(ctx):
    env = unittest.begin(ctx)
    add_all_calls = []

    def _args():
        return struct(
            set_param_file_format = lambda *_a, **_kw: None,
            add_all = lambda *a, **kw: add_all_calls.append((a, kw)),
        )

    fake_ctx = struct(
        label = struct(name = "member_test"),
        actions = struct(
            declare_file = lambda name: struct(basename = name, path = "out/" + name),
            args = _args,
            write = lambda **_kw: None,
        ),
    )
    write_package_roots(fake_ctx, depset([_fake_pkg("exec_pkg", "pkg", "3.8")]))
    asserts.equals(env, 1, len(add_all_calls), "write_package_roots adds packages once")
    asserts.equals(env, True, add_all_calls[0][1].get("uniquify", False), "write_package_roots sets uniquify = True")
    return unittest.end(env)

def _fake_dep(label, records, with_facts = True):
    info = struct(
        transitive_packages = depset(records),
        closure_facts = closure_facts(label if records else None, records, [], [], []) if with_facts else None,
    )
    return {DartInfo: info, "label": label}

def _stated_clean_closure_agreement_test_impl(ctx):
    """Every case `stated_clean_closure` accepts is accepted by `executable_package_error`, and every error case falls back."""
    env = unittest.begin(ctx)
    dep_a = _fake_dep("//pkgs/a:lib", [_fake_pkg("a", "pkgs/a", "3.8")])
    dep_b = _fake_dep("//pkgs/b:lib", [_fake_pkg("b", "pkgs/b", "3.7")])
    dep_root = _fake_dep("//:root_lib", [_fake_pkg("root_pkg", "", "3.8")])
    dep_nested = _fake_dep("//pkgs/a/sub:lib", [_fake_pkg("sub", "pkgs/a/sub", "3.8")])
    dep_outer = _fake_dep("//pkgs:lib", [_fake_pkg("outer", "pkgs", "3.9")])
    dep_no_facts = _fake_dep("//pkgs/nf:lib", [_fake_pkg("nf", "pkgs/nf", "3.8")], with_facts = False)

    # Pairs of (description, own_record, own_paths, deps, expect_clean, expect_err).
    cases = [
        ("matching dep package", _fake_pkg("a", "pkgs/a", "3.8"), ["pkgs/a/test/a_test.dart"], [dep_a, dep_b], True, False),
        ("absent package over clean closure", _fake_pkg("c", "pkgs/c", "3.8"), ["pkgs/c/bin/c.dart"], [dep_a, dep_b], True, False),
        ("absent root package with no root in deps", _fake_pkg("root_pkg", "", "3.8"), ["test/r_test.dart"], [dep_a], True, False),
        ("matching root package", _fake_pkg("root_pkg", "", "3.8"), ["test/r_test.dart"], [dep_root, dep_a], True, False),
        ("nested inside outer container package", _fake_pkg("a", "pkgs/a", "3.8"), ["pkgs/a/bin/a.dart"], [dep_outer], True, False),
        ("empty deps", _fake_pkg("a", "pkgs/a", "3.8"), ["pkgs/a/bin/a.dart"], [], True, False),
        ("own file outside stated root", _fake_pkg("a", "pkgs/a", "3.8"), ["pkgs/other/main.dart"], [dep_a], False, True),
        ("same name at different root", _fake_pkg("a", "pkgs/elsewhere", "3.8"), ["pkgs/elsewhere/main.dart"], [dep_a], False, True),
        ("same root under different name", _fake_pkg("renamed", "pkgs/a", "3.8"), ["pkgs/a/main.dart"], [dep_a], False, True),
        ("different root package at workspace root", _fake_pkg("other_root", "", "3.8"), ["main.dart"], [dep_root], False, True),
        ("mismatched language version", _fake_pkg("a", "pkgs/a", "3.7"), ["pkgs/a/main.dart"], [dep_a], False, True),
        ("silent exec over versioned dep", _fake_pkg("a", "pkgs/a", ""), ["pkgs/a/main.dart"], [dep_a], False, True),
        ("own file in deeper nested dep root", _fake_pkg("a", "pkgs/a", "3.8"), ["pkgs/a/sub/main.dart"], [dep_a, dep_nested], False, True),
        ("swapped name and root across two deps", _fake_pkg("a", "pkgs/b", "3.8"), ["pkgs/b/main.dart"], [dep_a, dep_b], False, True),
        ("root path containing lib segment falls back", _fake_pkg("in_lib", "pkgs/lib/sub", "3.8"), ["pkgs/lib/sub/main.dart"], [dep_a], False, False),
        ("dependency without closure_facts falls back", _fake_pkg("a", "pkgs/a", "3.8"), ["pkgs/a/main.dart"], [dep_no_facts], False, False),
    ]
    for desc, own, paths, deps, expect_clean, expect_err in cases:
        dep_pkgs = [p for d in deps for p in d[DartInfo].transitive_packages.to_list()]
        clean = stated_clean_closure(deps, own, paths)
        err = executable_package_error("//test:exe", own, "`package_name`", paths, dep_pkgs, lambda _r: "//dep")
        asserts.equals(env, expect_clean, clean != None, desc + " (stated_clean_closure)")
        asserts.equals(env, expect_err, err != None, desc + " (executable_package_error)")
        if clean != None:
            asserts.equals(env, None, err, desc + ": accepted clean closure must have no error")
    return unittest.end(env)

_error_parity_test = unittest.make(_error_parity_test_impl)
_package_roots_uniquify_test = unittest.make(_package_roots_uniquify_test_impl)
_stated_clean_closure_agreement_test = unittest.make(_stated_clean_closure_agreement_test_impl)

def executable_package_test_suite(name):
    """Declares unit and probe tests for `executable_package.bzl`.

    Args:
      name: Name of the generated `test_suite`.
    """
    executable_package_closure_probe(
        name = name + "_probe_absent",
        package_name = "ep_new",
        language_version = "3.8",
        main = "bin/direct_main.dart",
        deps = ["//dart/tests/modular_chain_fixture/chain_leaf"],
        check_dep_pkg = "chain_leaf",
        tags = ["manual"],
    )
    executable_package_clean_closure_test(
        name = name + "_probe_absent_clean_test",
        size = "small",
        expect_clean = True,
        expected_package_name = "ep_new",
        expected_language_version = "3.8",
        check_dep_pkg = "chain_leaf",
        target_under_test = ":" + name + "_probe_absent",
    )
    executable_package_closure_probe(
        name = name + "_probe_dirty",
        package_name = "ep_new",
        language_version = "3.8",
        main = "bin/direct_main.dart",
        deps = [
            "//dart/tests/exec_package_fixture/split:split_a",
            "//dart/tests/exec_package_fixture/split:split_b",
        ],
        check_dep_pkg = "ep_split",
        tags = ["manual"],
    )
    executable_package_clean_closure_test(
        name = name + "_probe_dirty_fallback_test",
        size = "small",
        expect_clean = False,
        expected_package_name = "ep_new",
        expected_language_version = "3.8",
        check_dep_pkg = "ep_split",
        target_under_test = ":" + name + "_probe_dirty",
    )
    small_unittest_suite(
        name + "_unit",
        _error_parity_test,
        _package_roots_uniquify_test,
        _stated_clean_closure_agreement_test,
    )
    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_unit",
            ":" + name + "_probe_absent_clean_test",
            ":" + name + "_probe_dirty_fallback_test",
        ],
    )
