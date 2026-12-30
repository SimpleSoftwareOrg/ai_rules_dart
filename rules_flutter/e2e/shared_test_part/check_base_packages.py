#!/usr/bin/env python3
"""Compares rules_flutter's list of the packages in the base of flutter_test with the built base.

A part that holds a kernel of the base is never used, so a package missing from
the list would silently cost the whole gain.
"""

import os
import pathlib
import re
import sys

PROJECT = pathlib.Path(os.environ["BUILD_WORKSPACE_DIRECTORY"])
OUTPUT_BASE = (PROJECT / "bazel-out").resolve().parents[2]
RULE = OUTPUT_BASE / "external/ai_rules_flutter+/flutter/private/flutter_kernel_module.bzl"
# Of the tests that track widget creation, and of those that do not.
KEYS = "flutter_test.*flutter_base.keys"

found = sorted((PROJECT / "bazel-out").glob("*/bin/external/**/" + KEYS))
if not found:
    sys.exit("no %s, build a test first" % KEYS)
block = re.search(r"_FLUTTER_TEST_BASE_PACKAGES = \{([^}]*)\}", RULE.read_text())
listed = set(re.findall(r'"([^"]+)"', block[1]))
for keys in found:
    held = set(re.findall(r"([^/\n]+?)(?:\.app_debug)?(?:\.tracked)?\.flutter\.kmod:", keys.read_text()))
    if held != listed:
        sys.exit("%s\nnot listed: %s\nlisted, not in the base: %s" % (keys, sorted(held - listed), sorted(listed - held)))
print("%d packages match in %d bases" % (len(listed), len(found)))
