# public-api: shim

"""Compatibility shim for `//dart/pub/internal:pub_scan.bzl` (removed after one release)."""

load(
    "//dart/pub/internal:pub_scan.bzl",
    _PUB_SCANNER_LABEL = "PUB_SCANNER_LABEL",
    _PUB_SCANNER_WINDOWS_LABEL = "PUB_SCANNER_WINDOWS_LABEL",
    _check_package_symlinks = "check_package_symlinks",
    _run_pub_archive_scan = "run_pub_archive_scan",
    _run_pub_archive_scans = "run_pub_archive_scans",
)

visibility("public")

# buildifier: disable=print
print("DEPRECATED: @rules_dart//dart/pub:pub_scan.bzl moved to @rules_dart//dart/pub/internal:pub_scan.bzl; the old path will be removed after one release.")

PUB_SCANNER_LABEL = _PUB_SCANNER_LABEL
PUB_SCANNER_WINDOWS_LABEL = _PUB_SCANNER_WINDOWS_LABEL
check_package_symlinks = _check_package_symlinks
run_pub_archive_scans = _run_pub_archive_scans
run_pub_archive_scan = _run_pub_archive_scan
