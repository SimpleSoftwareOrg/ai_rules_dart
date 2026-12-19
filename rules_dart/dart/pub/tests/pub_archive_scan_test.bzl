"""Unit tests for the pub archive header scan's pure Starlark half."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load(
    "//dart/pub/internal:pub_lock_package.bzl",
    _public_run = "run_pub_archive_scan",
)

# The spoke-facing names live on the public `pub_scan` module so
# `rules_flutter` reuses the same scan and walk; pin them here.
load(
    "//dart/pub/internal:pub_scan.bzl",
    _batch_run = "run_pub_archive_scans",
    _public_check = "check_package_symlinks",
    _public_scanner = "PUB_SCANNER_LABEL",
    _public_scanner_windows = "PUB_SCANNER_WINDOWS_LABEL",
    _scan_run = "run_pub_archive_scan",
)
load(
    "//dart/pub/private:pub_archive_scan.bzl",
    "archive_entry_error",
    "archive_path_error",
    "scan_error",
)
load("//dart/pub/private:pub_symlink.bzl", _walk_check = "check_package_symlinks")
load("//dart/tests:small_suite.bzl", "small_unittest_suite")

visibility(["//dart/..."])

def _error_test_impl(ctx):
    env = unittest.begin(ctx)
    hard = archive_entry_error("evil_pkg", "lib/evil.dart", "hard-link", "../outside.txt")
    asserts.true(env, "evil_pkg" in hard, "hard-link diagnostic names the package: %s" % hard)
    asserts.true(env, "lib/evil.dart" in hard, "hard-link diagnostic names the path: %s" % hard)
    asserts.true(env, "hard-link" in hard, "hard-link diagnostic names the kind: %s" % hard)
    asserts.true(env, "../outside.txt" in hard, "hard-link diagnostic names the raw target: %s" % hard)
    link = archive_entry_error("evil_pkg", "lib/evil.dart", "symlink", "/etc/passwd")
    asserts.true(env, "evil_pkg" in link and "lib/evil.dart" in link, "symlink diagnostic names the package and path: %s" % link)
    asserts.true(env, "symlink" in link and "/etc/passwd" in link, "symlink diagnostic names the kind and raw target: %s" % link)
    asserts.true(
        env,
        link.startswith('pub package "evil_pkg": symlink "lib/evil.dart" escapes the package'),
        "symlink diagnostic shares the walk diagnostic's prefix so one grep matches either guard: %s" % link,
    )
    path = archive_path_error("evil_pkg", "../outside.dart")
    asserts.true(env, "evil_pkg" in path and "../outside.dart" in path, "path diagnostic names the package and path: %s" % path)
    asserts.true(
        env,
        path.startswith('pub package "evil_pkg": entry "../outside.dart" escapes the package'),
        "path diagnostic shares the walk diagnostic's vocabulary: %s" % path,
    )
    scan = scan_error("evil_pkg", "the tar archive is truncated")
    asserts.true(env, "evil_pkg" in scan and "the tar archive is truncated" in scan, "scan diagnostic names the package and detail: %s" % scan)
    return unittest.end(env)

def _reexport_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, _walk_check, _public_check, "the public walk re-export is the walk function")
    asserts.equals(env, _scan_run, _public_run, "the spoke-facing scan re-export is the scanner call")
    asserts.true(env, _batch_run != _scan_run, "the planning batch entry point is distinct from the single-archive scan")
    asserts.equals(env, Label("@dart_pub_scanner//:scanner"), _public_scanner, "the scanner label names the shared repository")
    asserts.equals(env, Label("@dart_pub_scanner//:scanner.exe"), _public_scanner_windows, "the Windows scanner label names the shared repository")
    return unittest.end(env)

_t2_test = unittest.make(_error_test_impl)
_t3_test = unittest.make(_reexport_test_impl)

def pub_archive_scan_test_suite(name):
    small_unittest_suite(
        name,
        _t2_test,
        _t3_test,
    )
