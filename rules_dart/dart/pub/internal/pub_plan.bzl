# Internal to rules_flutter. No promise; may change in any release.

"""Internal entry point for the pub planner, for rules_flutter."""

load("//dart/pub/private:package_graph.bzl", _package_graph_json = "package_graph_json")
load("//dart/pub/private:pub_emit.bzl", _own_dep_labels = "own_dep_labels")
load(
    "//dart/pub/private:pub_plan.bzl",
    _PLAN_FACTS_SCHEMA = "PLAN_FACTS_SCHEMA",
    _hosted_plan_key = "hosted_plan_key",
    _plan_pub_graph = "plan_pub_graph",
    _read_pub_plans = "read_pub_plans",
)
load("//dart/pub/private:scc.bzl", _plan_scope_sccs = "plan_scope_sccs")

visibility("public")

PLAN_FACTS_SCHEMA = _PLAN_FACTS_SCHEMA
hosted_plan_key = _hosted_plan_key
plan_pub_graph = _plan_pub_graph
read_pub_plans = _read_pub_plans
plan_scope_sccs = _plan_scope_sccs
own_dep_labels = _own_dep_labels
package_graph_json = _package_graph_json
