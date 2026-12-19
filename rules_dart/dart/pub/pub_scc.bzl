# public-api: shim

"""Compatibility shim for `//dart/pub/internal:pub_scc.bzl` (removed after one release)."""

load(
    "//dart/pub/internal:pub_scc.bzl",
    _compute_sccs = "compute_sccs",
    _package_dep_graph = "package_dep_graph",
    _scc_member_deps_error = "scc_member_deps_error",
    _scc_members_connectivity_error = "scc_members_connectivity_error",
    _scc_planned_deps_error = "scc_planned_deps_error",
    _scc_repo_name = "scc_repo_name",
    _scope_pubspec_path = "scope_pubspec_path",
    _scratch_pubspec_error = "scratch_pubspec_error",
    _spoke_planned_deps_error = "spoke_planned_deps_error",
)

visibility("public")

# buildifier: disable=print
print("DEPRECATED: @rules_dart//dart/pub:pub_scc.bzl moved to @rules_dart//dart/pub/internal:pub_scc.bzl; the old path will be removed after one release.")

compute_sccs = _compute_sccs
package_dep_graph = _package_dep_graph
scc_repo_name = _scc_repo_name

scratch_pubspec_error = _scratch_pubspec_error
scope_pubspec_path = _scope_pubspec_path

scc_planned_deps_error = _scc_planned_deps_error
scc_member_deps_error = _scc_member_deps_error
spoke_planned_deps_error = _spoke_planned_deps_error
scc_members_connectivity_error = _scc_members_connectivity_error
