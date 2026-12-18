"""Unit tests for Windows runner PDB/compilation-mode options."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("//flutter/private:flutter_windows_application.bzl", "windows_runner_mode_options")
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

def _fastbuild_disables_pdb_test_impl(ctx):
    env = unittest.begin(ctx)
    opts = windows_runner_mode_options("fastbuild")
    asserts.equals(env, ["fastbuild", "generate_pdb_file"], opts.unsupported_features)
    asserts.equals(env, ["/Od"], opts.compile_flags)
    asserts.equals(env, ["/DEBUG:NONE", "/INCREMENTAL:NO"], opts.link_flags)
    return unittest.end(env)

def _opt_disables_pdb_test_impl(ctx):
    env = unittest.begin(ctx)
    opts = windows_runner_mode_options("opt")
    asserts.equals(env, ["fastbuild", "generate_pdb_file"], opts.unsupported_features)
    asserts.equals(env, [], opts.compile_flags)
    asserts.equals(env, ["/DEBUG:NONE", "/INCREMENTAL:NO"], opts.link_flags)
    return unittest.end(env)

def _dbg_keeps_pdb_test_impl(ctx):
    env = unittest.begin(ctx)
    opts = windows_runner_mode_options("dbg")
    asserts.equals(env, [], opts.unsupported_features)
    asserts.equals(env, [], opts.compile_flags)
    asserts.equals(env, [], opts.link_flags)
    return unittest.end(env)

_fastbuild_disables_pdb_test = unittest.make(_fastbuild_disables_pdb_test_impl)
_opt_disables_pdb_test = unittest.make(_opt_disables_pdb_test_impl)
_dbg_keeps_pdb_test = unittest.make(_dbg_keeps_pdb_test_impl)

def windows_runner_options_test_suite(name):
    """Registers unit tests for `windows_runner_mode_options`.

    Args:
        name: The test suite name.
    """
    small_unittest_suite(
        name,
        _fastbuild_disables_pdb_test,
        _opt_disables_pdb_test,
        _dbg_keeps_pdb_test,
    )
