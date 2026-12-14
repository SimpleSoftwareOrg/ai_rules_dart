#!/usr/bin/env bash
set -euo pipefail
. "$HEAD/.optlab/lib.sh"
export GOFLAGS=-mod=mod
prof() { # NAME DIR TARGETS...: analysis in a fresh output base with the downloads present, Starlark and JSON profile
  local n=$1 d=$2; shift 2
  cd "$BASE/rules_flutter/e2e/$d"
  bazel build --nobuild --repository_cache="$RUNNER_TEMP/rc" "$@" > "$OUT/$n.first.log" 2>&1 || { tail -40 "$OUT/$n.first.log"; return 0; }
  bazel clean --expunge >/dev/null 2>&1
  local t0=$(date +%s%N)
  bazel build --nobuild --repository_cache="$RUNNER_TEMP/rc" --profile="$OUT/$n.json.gz" --starlark_cpu_profile="$OUT/$n.pprof" "$@" > "$OUT/$n.log" 2>&1
  say "### $n: $(( ($(date +%s%N) - t0) / 1000000 )) ms wall, fresh output base, downloads present"
  say '```'; grep -E "Analyzed|Elapsed" "$OUT/$n.log" | tee -a "$GITHUB_STEP_SUMMARY" || true
  go tool pprof -top -nodecount=45 "$OUT/$n.pprof" 2>/dev/null | tee -a "$GITHUB_STEP_SUMMARY"
  go tool pprof -top -cum -nodecount=110 "$OUT/$n.pprof" > "$OUT/$n.cum.txt" 2>/dev/null; cat "$OUT/$n.cum.txt"
  say '```'
  python3 -I - "$OUT/$n.json.gz" <<'P'
import gzip, json, sys, collections
e = json.load(gzip.open(sys.argv[1]))["traceEvents"]
c = collections.defaultdict(float); rows = []
for x in e:
    if x.get("ph") == "X":
        c[x.get("cat", "?")] += x["dur"] / 1e3
        if x.get("cat") in ("repository rule", "Starlark repository function call", "fetching repository", "Fetching repository", "module extension evaluation") or "epository" in x.get("cat", "") or "xtension" in x.get("cat", ""): rows.append((x["dur"] / 1e3, x["cat"], x["name"], x["ts"] / 1e3))
print("categories (ms, summed):", {k: round(v) for k, v in sorted(c.items(), key=lambda i: -i[1])[:25]})
for r in sorted(rows, reverse=True)[:45]: print("%9.0f ms  %-40s %s @%.0f" % r)
P
  bazel clean --expunge >/dev/null 2>&1; bazel shutdown
}
IOS="--config=linux_analysis --platforms=@rules_flutter//flutter/platforms:ios_arm64 --ios_multi_cpus=arm64"
T=""; for p in cloud_firestore firebase_auth firebase_core firebase_messaging google_maps_flutter_ios image_picker_ios webview_flutter_wkwebview url_launcher_ios permission_handler_apple; do T="$T @deps__$p//:${p}_apple_ios"; done
prof matrix ios_plugin_matrix $IOS $T
prof pods ios_pods --config=linux_analysis -c dbg //:app
prof hello hello_world -c dbg //:hello_world_app
