#!/usr/bin/env bash
# Survey: where the time of a pub fetch and of an extension re-evaluation goes.
set -euo pipefail
. "$GITHUB_WORKSPACE/head/.optlab/lib.sh"
prof() { (cd "$1" && shift && local n="$1" && shift && bazel "$@" --profile="$OUT/$n.profile.gz" >"$SCR/$n.out" 2>"$SCR/$n.err" || { tail -50 "$SCR/$n.err"; exit 1; }; grep -iE "elapsed|Evaluat" "$SCR/$n.err" | tail -2 || true); }
survey() {
  local tag="$1" ws="$2"
  say "## $tag"
  local t0=$SECONDS; prof "$ws" $tag-cold query 'labels(actual, @h0//:all)'; say "cold (network, SDK included): $((SECONDS - t0)) s; $(wc -l <"$SCR/$tag-cold.out") targets"
  local O; O=$(ob "$ws")
  du -sm "$O"/external/* 2>/dev/null | sort -rn | head -25 | tee -a "$OUT/$tag-sizes.txt" || true
  for r in "$O"/external/*h0__*/; do echo "$(find "$r" -type f | wc -l) $(du -sk "$r" | cut -f1) $(basename "$r")"; done | sort -rn >"$OUT/$tag-spokes.txt"
  for m in "$O"/external/*.marker; do echo "$(grep -cE '^(FILE|DIRENTS|DIRTREE|ENV|REPO_MAPPING)' "$m" || true) $(basename "$m")"; done | sort -rn >"$OUT/$tag-markers.txt"
  cp "$(ls "$O"/external/@*h0__*.marker | head -1)" "$OUT/$tag-one.marker" || true
  cp "$ws/MODULE.bazel.lock" "$OUT/$tag-MODULE.bazel.lock"
  say "spokes: $(wc -l <"$OUT/$tag-spokes.txt"), files $(awk '{s+=$1} END{print s}' "$OUT/$tag-spokes.txt"), KB $(awk '{s+=$2} END{print s}' "$OUT/$tag-spokes.txt"); lockfile $(wc -c <"$ws/MODULE.bazel.lock") bytes; markers $(wc -l <"$OUT/$tag-markers.txt") with $(awk '{s+=$1} END{print s}' "$OUT/$tag-markers.txt") recorded inputs"
  for i in 1 2 3; do
    (cd "$ws" && bazel shutdown); chmod -R u+w "$O"/external/*h0__* ; rm -rf "$O"/external/*h0__* "$O"/external/@*h0__*
    (cd "$ws" && bazel info release >/dev/null 2>&1)
    local a=$(date +%s.%N); prof "$ws" $tag-spokes$i query 'labels(actual, @h0//:all)'; say "spokes again, archives in the repository cache: $(echo "$(date +%s.%N) - $a" | bc) s"
  done
  for i in 1 2 3; do
    (cd "$ws" && bazel shutdown && bazel info release >/dev/null 2>&1)
    local a=$(date +%s.%N); prof "$ws" $tag-restart$i query 'labels(actual, @h0//:all)'; say "server restarted, nothing fetched: $(echo "$(date +%s.%N) - $a" | bc) s"
  done
  local lock; lock="$ws/h0/pubspec.lock"; [ -f "$lock" ] || lock="$ws/pubspec.lock"
  for i in 1 2 3; do
    echo "# salt $i" >>"$lock"
    local a=$(date +%s.%N); prof "$ws" $tag-lockedit$i query 'labels(actual, @h0//:all)'; say "comment added to the lock: $(echo "$(date +%s.%N) - $a" | bc) s"
  done
  local a=$(date +%s.%N); prof "$ws" $tag-noop query 'labels(actual, @h0//:all)'; say "no-op: $(echo "$(date +%s.%N) - $a" | bc) s"
  (cd "$ws" && bazel shutdown)
}
mk_dart "$SCR/d" "$BASE" "$BASE/rules_dart/e2e/build_runner/pubspec.lock"
mk_flutter "$SCR/f" "$BASE" "$BASE/rules_flutter/e2e/android_plugins/pubspec.lock"
survey dart "$SCR/d"
survey flutter "$SCR/f"
