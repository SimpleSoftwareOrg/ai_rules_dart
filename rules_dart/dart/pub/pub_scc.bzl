"""Public entry point for pub cycle planning and its checks.

A rule set with its own pub hub can reuse rules_dart's cycle planner instead
of copying it. This module re-exports the implementation in
`//dart/pub/private`; those private modules stay the single implementation,
and their docstrings describe each function's arguments, result and failure
message. Load from `//dart/pub:pub_scc.bzl`, not from `//dart/pub/private`,
which is not public.

Planner (`compute_sccs`, `package_dep_graph`, `scc_repo_name`):
  `compute_sccs` takes a dict of package name to dependency names and returns
  a list of components, each a sorted list of names, with singletons included.
  It is deterministic: nodes and successors are visited in sorted order and
  the outer list is sorted by each component's first member, so the same graph
  always yields the same list whatever order the caller built the map in.
  `package_dep_graph` builds that graph for one lock scope, dropping edges to
  names outside the scope and self-edges; `scc_repo_name` names the merged
  repository for one component from its sorted members.

Pubspec check (`scratch_pubspec_error`, `scope_pubspec_path`):
  `scope_pubspec_path` checks one fetched package's pubspec under
  `scratch_pubspec_error`'s narrowed check and returns its path, for
  `yaml_to_json`.

Verification (`scc_planned_deps_error`, `scc_member_deps_error`,
`spoke_planned_deps_error`, `scc_members_connectivity_error`):
  Each returns None when the real pubspec agrees with the plan, or the
  repository rule's failure message naming the planned and real names and the
  lockfile recovery step when it does not. Call them before generating a
  repository, exactly as the rules in `//dart/pub` do.

This is the API another module extension consumes. It promises the behaviour
described here and in the re-exported functions' docstrings, nothing more.
"""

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

# Planner: the graph, its components, and the merged repository name.
compute_sccs = _compute_sccs
package_dep_graph = _package_dep_graph
scc_repo_name = _scc_repo_name

# The narrowed read of a fetched pubspec.
scratch_pubspec_error = _scratch_pubspec_error
scope_pubspec_path = _scope_pubspec_path

# Verification: each decision returns None on a match or the fetch failure.
scc_planned_deps_error = _scc_planned_deps_error
scc_member_deps_error = _scc_member_deps_error
spoke_planned_deps_error = _spoke_planned_deps_error
scc_members_connectivity_error = _scc_members_connectivity_error
