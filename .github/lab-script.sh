#!/usr/bin/env bash
set -euo pipefail
cd rules_dart
bep="$(mktemp)"
trap 'rm -f "$bep"; bazel shutdown || true' EXIT
bazel test \
  --flaky_test_attempts=1 \
  --nocache_test_results \
  --test_arg=--test-randomize-ordering-seed=random \
  --test_output=errors \
  --build_event_json_file="$bep" \
  //dart/private/tools:analysis_cache_test \
  //dart/private/tools:module_compiler_test \
  //dart/private/tools:test_runner_coverage_test
python3 - "$bep" <<'PY'
import json, sys
rows = []
with open(sys.argv[1], encoding="utf-8") as f:
    for line in f:
        if not line.strip():
            continue
        ev = json.loads(line)
        ident = ev.get("id", {})
        if "testResult" in ident:
            tr = ident["testResult"]
            res = ev.get("testResult", {})
            rows.append((tr["label"], tr.get("shard", 1), res.get("status"), res.get("testAttemptDuration")))
for label, shard, status, dur in sorted(rows):
    print(f"SHARD {label} shard={shard} status={status} duration={dur}")
PY
python3 -I ../.github/workflows/flake_sweep_check.py --timing "$bep"
