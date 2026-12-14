#!/usr/bin/env bash
# Files and members of the repository's own tools that nothing reads or calls.
set -euo pipefail
. "$GITHUB_WORKSPACE/head/.optlab/lib.sh"
say "left in the branch: $(git -C "$HEAD" grep -lE 'doc_check[:/]stardoc_output|edgeCount' -- 'rules_*' '.github' | xargs)"
tests_ab dart_docs rules_dart '//docs/... + //tool/...' .
tests_ab flutter_docs rules_flutter '//docs/... + //tools/doc_check/...' .
tests_ab dart_tools rules_dart/tools '//perf/... + //inventory/...' .
