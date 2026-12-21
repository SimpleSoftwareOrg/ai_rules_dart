"""Loads the rules_pkg rules used by the `.deb` packaging recipe."""

load("@rules_pkg//pkg:deb.bzl", "pkg_deb")  # @unused
load("@rules_pkg//pkg:mappings.bzl", "pkg_attributes", "pkg_files", "pkg_mklink", "strip_prefix")  # @unused
load("@rules_pkg//pkg:tar.bzl", "pkg_tar")  # @unused
