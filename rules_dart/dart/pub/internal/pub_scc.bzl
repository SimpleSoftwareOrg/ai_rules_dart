# Internal to rules_flutter. No promise; may change in any release.

"""Internal entry point for pub cycle planning and its checks."""

load(
    "//dart/pub/private:pub_scc_facts.bzl",
    _scope_pubspec_path = "scope_pubspec_path",
    _scratch_pubspec_error = "scratch_pubspec_error",
)
load(
    "//dart/pub/private:pub_scc_verify.bzl",
    _scc_member_deps_error = "scc_member_deps_error",
    _scc_members_connectivity_error = "scc_members_connectivity_error",
    _scc_planned_deps_error = "scc_planned_deps_error",
    _spoke_planned_deps_error = "spoke_planned_deps_error",
)
load(
    "//dart/pub/private:scc.bzl",
    _compute_sccs = "compute_sccs",
    _package_dep_graph = "package_dep_graph",
    _scc_repo_name = "scc_repo_name",
)

visibility("public")

compute_sccs = _compute_sccs
package_dep_graph = _package_dep_graph
scc_repo_name = _scc_repo_name

scratch_pubspec_error = _scratch_pubspec_error
scope_pubspec_path = _scope_pubspec_path

scc_planned_deps_error = _scc_planned_deps_error
scc_member_deps_error = _scc_member_deps_error
spoke_planned_deps_error = _spoke_planned_deps_error
scc_members_connectivity_error = _scc_members_connectivity_error
