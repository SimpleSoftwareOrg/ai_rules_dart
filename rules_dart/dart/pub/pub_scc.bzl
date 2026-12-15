# public-api: shim

"""Compatibility shim for `//dart/pub/internal:pub_scc.bzl` (removed after one release)."""

load(
    "//dart/pub/internal:pub_scc.bzl",
    _READER_SOURCE_LABELS = "READER_SOURCE_LABELS",
    _compute_sccs = "compute_sccs",
    _fact_deps_error = "fact_deps_error",
    _git_fact_key = "git_fact_key",
    _hosted_fact_key = "hosted_fact_key",
    _lookup_fact_deps = "lookup_fact_deps",
    _package_dep_graph = "package_dep_graph",
    _parser_schema = "parser_schema",
    _parser_texts_digest = "parser_texts_digest",
    _record_scope_facts = "record_scope_facts",
    _scc_member_deps_error = "scc_member_deps_error",
    _scc_members_connectivity_error = "scc_members_connectivity_error",
    _scc_planned_deps_error = "scc_planned_deps_error",
    _scc_repo_name = "scc_repo_name",
    _scope_pubspec_path = "scope_pubspec_path",
    _scratch_pubspec_error = "scratch_pubspec_error",
    _split_scope_facts = "split_scope_facts",
    _spoke_planned_deps_error = "spoke_planned_deps_error",
)

visibility("public")

# buildifier: disable=print
print("DEPRECATED: @rules_dart//dart/pub:pub_scc.bzl moved to @rules_dart//dart/pub/internal:pub_scc.bzl; the old path will be removed after one release.")

compute_sccs = _compute_sccs
package_dep_graph = _package_dep_graph
scc_repo_name = _scc_repo_name

READER_SOURCE_LABELS = _READER_SOURCE_LABELS
parser_schema = _parser_schema
parser_texts_digest = _parser_texts_digest
hosted_fact_key = _hosted_fact_key
git_fact_key = _git_fact_key
fact_deps_error = _fact_deps_error
lookup_fact_deps = _lookup_fact_deps
split_scope_facts = _split_scope_facts
record_scope_facts = _record_scope_facts
scratch_pubspec_error = _scratch_pubspec_error
scope_pubspec_path = _scope_pubspec_path

scc_planned_deps_error = _scc_planned_deps_error
scc_member_deps_error = _scc_member_deps_error
spoke_planned_deps_error = _spoke_planned_deps_error
scc_members_connectivity_error = _scc_members_connectivity_error
