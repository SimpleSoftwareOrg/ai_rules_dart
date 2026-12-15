# public-api: shim

"""Compatibility shim for `//dart/pub/internal:pub_plan.bzl` (removed after one release)."""

load(
    "//dart/pub/internal:pub_plan.bzl",
    _PLAN_FACTS_SCHEMA = "PLAN_FACTS_SCHEMA",
    _hosted_plan_key = "hosted_plan_key",
    _own_dep_labels = "own_dep_labels",
    _package_graph_json = "package_graph_json",
    _plan_pub_graph = "plan_pub_graph",
    _plan_scope_sccs = "plan_scope_sccs",
    _read_pub_plans = "read_pub_plans",
)

visibility("public")

# buildifier: disable=print
print("DEPRECATED: @rules_dart//dart/pub:pub_plan.bzl moved to @rules_dart//dart/pub/internal:pub_plan.bzl; the old path will be removed after one release.")

PLAN_FACTS_SCHEMA = _PLAN_FACTS_SCHEMA
hosted_plan_key = _hosted_plan_key
plan_pub_graph = _plan_pub_graph
read_pub_plans = _read_pub_plans
plan_scope_sccs = _plan_scope_sccs
own_dep_labels = _own_dep_labels
package_graph_json = _package_graph_json
