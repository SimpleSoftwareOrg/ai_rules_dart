#!/usr/bin/env bash
# //flutter:profile (default scope) on macOS: what a switch from a release build to profile (`--config=profile` of the README)
# rebuilds in e2e/macos_example //:app. A = main, B = `scope = "target"` on the flag. Per side: `-c opt` build (untimed), then
# `-c opt --@rules_flutter//flutter:profile` with a profile: executed actions, [for tool] actions by mnemonic.
set -euo pipefail
. "$GITHUB_WORKSPACE/head/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
E=rules_flutter/e2e/macos_example
P=--@rules_flutter//flutter:profile
dir() { if [ "$1" = a ]; then echo "$BASE/$E"; else echo "$HEAD/$E"; fi; }
bz() { local s="$1"; shift; local c="$1"; shift; (cd "$(dir "$s")" && bazel --output_base="$SCR/ob-$s" "$c" --repository_cache="$RC" --noshow_progress "$@"); }
export -f dir bz; export E P SCR RC OUT
tools() { python3 - "$1" <<'PY'
import gzip, json, sys, collections
ev = json.load(gzip.open(sys.argv[1]))["traceEvents"]
acts = [e for e in ev if e.get("cat") == "action processing"]
tool = [e for e in acts if "[for tool]" in e["name"]]
m = collections.Counter((e.get("args") or {}).get("mnemonic", "?") for e in tool)
print(f"  {len(acts)} actions {sum(e['dur'] for e in acts)/1e6:.1f} s; for tool: {len(tool)} actions {sum(e['dur'] for e in tool)/1e6:.1f} s: " + ", ".join(f"{k} {v}" for k, v in m.most_common(12)))
PY
}
export -f tools
side() {
  local s="$1"; mkdir -p "$OUT/prof"
  bz $s build -c opt //:app --profile="$OUT/prof/rel-$s.gz" >"$OUT/$s.rel.log" 2>&1 || { tail -100 "$OUT/$s.rel.log"; echo "FAILED: $s release"; return 1; }
  echo "$s release: $(grep -E 'INFO: Elapsed' "$OUT/$s.rel.log")"; tools "$OUT/prof/rel-$s.gz"
  bz $s build -c opt $P //:app --profile="$OUT/prof/flip-$s.gz" >"$OUT/$s.prof.log" 2>&1 || { tail -100 "$OUT/$s.prof.log"; echo "FAILED: $s profile"; return 1; }
  echo "$s flip to profile: $(grep -E 'INFO: Elapsed|processes' "$OUT/$s.prof.log" | tr '\n' ' ')"
  python3 "$HEAD/.optlab/profsum.py" "$OUT/prof/flip-$s.gz"; tools "$OUT/prof/flip-$s.gz"
  (cd "$(dir $s)" && bazel --output_base="$SCR/ob-$s" shutdown)
}
side_a() { side a; }
side_b() { side b; }
SMOKE_LIMIT=100 smoke true
export SECTION_LIMIT=1000
section a side_a
export SECTION_LIMIT=900
section b side_b
finish
