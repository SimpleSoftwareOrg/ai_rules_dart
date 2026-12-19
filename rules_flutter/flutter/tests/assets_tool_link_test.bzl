"""Unit tests of the `gen_snapshot` flags that link the Flutter asset tool.

A macOS `dartaotruntime` of Dart 3.14 is killed (exit 137) when it loads an
`app-aot-elf` snapshot (#909), so a macOS host links the asset tool as a
Mach-O dylib and every other host keeps ELF.
"""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("//flutter/private:flutter_assets_tool.bzl", "assets_tool_link_flags")
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

def _macho_test_impl(ctx):
    env = unittest.begin(ctx)
    flags = assets_tool_link_flags("out/assets_tool.aot", True)
    asserts.equals(env, ["--snapshot_kind=app-aot-macho-dylib", "--macho=out/assets_tool.aot"], flags)
    asserts.false(env, "--snapshot_kind=app-aot-elf" in flags, "a macOS asset tool is not linked as ELF")
    return unittest.end(env)

def _elf_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, ["--snapshot_kind=app-aot-elf", "--elf=out/assets_tool.aot"], assets_tool_link_flags("out/assets_tool.aot", False))
    return unittest.end(env)

_macho_test = unittest.make(_macho_test_impl)
_elf_test = unittest.make(_elf_test_impl)

def assets_tool_link_test_suite(name):
    """Defines the unit tests of the asset tool's link flags.

    Args:
      name: The test_suite target name.
    """
    small_unittest_suite(name, _macho_test, _elf_test)
