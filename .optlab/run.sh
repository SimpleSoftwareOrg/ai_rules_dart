#!/usr/bin/env bash
# The experiment. $BASE: checkout of the main commit this branch starts from. $HEAD: checkout of this branch.
# $AB: the paired A/B timer. Put files to keep into $GITHUB_WORKSPACE/optlab-out, tables into $GITHUB_STEP_SUMMARY.
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc # setup-bazel names one output base, which two workspaces would share
python3 "$AB" --name self-test --pairs 5 --a "sleep 0.2" --b "sleep 0.1"
