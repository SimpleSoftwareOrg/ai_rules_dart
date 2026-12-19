"""Canonical Bazel repository name of `rules_flutter` for `flutter:ide`."""

visibility(["//flutter/private/ide/..."])

RULES_FLUTTER_REPO = Label("//flutter:ide.bzl").repo_name
