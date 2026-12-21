"""The canonical name of the repository this ruleset is built in."""

visibility(["//dart/private/dev/..."])

RULES_DART_REPO = Label("//dart:defs.bzl").repo_name
