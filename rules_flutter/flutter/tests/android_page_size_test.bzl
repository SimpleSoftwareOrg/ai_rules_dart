"""Tests of the 16 KB page check: its default level (`page_size.bzl`), and the action of
`rdf_page_size_check` on a directory of native libraries (a tree artifact, as rdf_native_dir gives)."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//flutter/private/android_model:page_size.bzl", "page_size_level")
load("//flutter/private/android_model:rules.bzl", "rdf_native_dir", "rdf_page_size_check")
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

def _default_level_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, "error", page_size_level(None, "release", 35), "a release build that targets 35: Play refuses it")
    asserts.equals(env, "error", page_size_level(None, "release", 36), "a release build that targets 36")
    asserts.equals(env, "warn", page_size_level(None, "release", 34), "a release build below 35 (Android TV, XR)")
    asserts.equals(env, "warn", page_size_level(None, "release", 0), "a release build without a targetSdk in the pin")
    asserts.equals(env, "warn", page_size_level(None, "profile", 36), "a profile build")
    asserts.equals(env, "warn", page_size_level(None, "debug", 36), "a debug build")
    return unittest.end(env)

_default_level_test = unittest.make(_default_level_test_impl)

def _set_level_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, "warn", page_size_level("warn", "release", 36), "warn on a release build that targets 36: the way back")
    asserts.equals(env, "off", page_size_level("off", "release", 36), "off")
    asserts.equals(env, "error", page_size_level("error", "debug", 21), "error on any build")
    return unittest.end(env)

_set_level_test = unittest.make(_set_level_test_impl)

def _tree_impl(ctx):
    """A directory known only when it is built, as the libraries of build hooks are."""
    tree = ctx.actions.declare_directory(ctx.label.name)
    ctx.actions.run_shell(outputs = [tree], command = "mkdir -p " + tree.path, toolchain = None)
    return [DefaultInfo(files = depset([tree]))]

_tree = rule(implementation = _tree_impl, doc = "A tree artifact standing in for a directory of native libraries.")

def _tool_stub_impl(ctx):
    exe = ctx.actions.declare_file(ctx.label.name)
    ctx.actions.write(exe, "", is_executable = True)
    return [DefaultInfo(executable = exe)]

_tool_stub = rule(implementation = _tool_stub_impl, executable = True, doc = "An executable standing in for the tool and llvm-strip.")

def _tree_lib_test_impl(ctx):
    """The directory goes to the checker as one `--lib-file` (it walks it), and is an input."""
    env = analysistest.begin(ctx)
    actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "RdfPageSizeCheck"]
    asserts.equals(env, 1, len(actions), "one RdfPageSizeCheck action")
    if not actions:
        return analysistest.end(env)
    trees = [f for f in actions[0].inputs.to_list() if f.is_directory]
    asserts.equals(env, 1, len(trees), "the directory is an input: %s" % actions[0].inputs.to_list())
    argv = actions[0].argv
    if trees:
        i = argv.index("--lib") if "--lib" in argv else -1
        asserts.equals(
            env,
            ["--lib", "lib/x86_64/", "--lib-file", trees[0].path, "--lib-origin", "//:app (build hooks)"],
            argv[i:i + 6],
            "one --lib for the directory, its path as --lib-file: %s" % argv,
        )
    return analysistest.end(env)

_tree_lib_test = analysistest.make(_tree_lib_test_impl, doc = "Checks the page size check of a directory of native libraries.")

def android_page_size_test_suite(name):
    """Defines the tests of `page_size.bzl` and of `rdf_page_size_check` on a directory.

    Args:
      name: The test_suite target name.
    """
    small_unittest_suite(name + "_level", _default_level_test, _set_level_test)
    _tree(name = name + "_hook_libs", tags = ["manual"])
    _tool_stub(name = name + "_tool", tags = ["manual"])
    rdf_native_dir(
        name = name + "_native_dir",
        srcs = [":" + name + "_hook_libs"],
        origins = ["//:app (build hooks)"],
        abi = "x86_64",
        strip = ":" + name + "_tool",
        tool = ":" + name + "_tool",
        tags = ["manual"],
    )
    rdf_page_size_check(
        name = name + "_check",
        natives = [":" + name + "_native_dir"],
        level = "error",
        tool = ":" + name + "_tool",
        tags = ["manual"],
    )
    _tree_lib_test(name = name + "_tree_lib", target_under_test = ":" + name + "_check", size = "small")
    native.test_suite(name = name, tests = [":" + name + "_level", ":" + name + "_tree_lib"])
