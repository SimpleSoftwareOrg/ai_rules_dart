#!/usr/bin/env bash
# Windows: the debug desktop bundle with links (B) against copies (A). e2e/windows_example `-c dbg //:app`, body edits of lib/main.dart.
# Both sides share one download cache and one disk cache (the tools compile the same on both sides), each has its own output base.
# Measured: the bundle action per edit from profiles (8 edits a side, alternating), edit + build wall (10 pairs), the bundle's files,
# and whether each side's app.exe starts and stays up.
set -euo pipefail
export GITHUB_WORKSPACE="${GITHUB_WORKSPACE//\\//}" RUNNER_TEMP="${RUNNER_TEMP//\\//}" MSYS2_ARG_CONV_EXCL="*" MSYS_NO_PATHCONV=1
export BASE="${BASE//\\//}" HEAD="${HEAD//\\//}" AB="${AB//\\//}"
for f in "$HOME/.bazelrc" "$(cygpath -u "$USERPROFILE")/.bazelrc"; do [ -f "$f" ] || touch "$f"; sed -i '/output_base/d' "$f"; done
python3() { python "$@"; }
export -f python3
. "$GITHUB_WORKSPACE/head/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
WS=rules_flutter/e2e/windows_example; A="$BASE/$WS"; B="$HEAD/$WS"; Q=C:/q; mkdir -p "$Q"
userrc() { printf 'startup --output_base=%s\nstartup --windows_enable_symlinks\ncommon --repository_cache=%s/rc\ncommon --disk_cache=%s/dc\ncommon --noshow_progress\n' "$2" "$Q" "$Q" >"$1/.bazelrc.user"; cat "$1/.bazelrc.user"; }
cat >"$Q/edit.sh" <<'E'
f="$1/lib/main.dart"; n=$(date +%s%N); perl -pi -e "s/'Hello from rules_flutter![^']*'/'Hello from rules_flutter! $n'/" "$f"; grep -q "$n" "$f"
E
smoke_() {
  python -m py_compile "$AB"; bash -n "$HEAD/.optlab/run.sh"
  say "$(uname -a | cut -c1-100); $(nproc) CPUs; admin: $(net session >/dev/null 2>&1 && echo yes || echo no)"
  git -C "$HEAD" diff --stat "$(git -C "$BASE" rev-parse HEAD)" HEAD -- rules_flutter | tail -3
}
fill() {
  userrc "$A" C:/o/a; userrc "$B" C:/o/b
  (cd "$A" && last 4 bazel build -c dbg //:app) || { bad "A does not build"; return 1; }
  (cd "$B" && last 4 bazel build -c dbg //:app) || { bad "B does not build"; return 1; }
}
inspect() {
  local v d
  for v in a b; do [ $v = a ] && d="$A" || d="$B"
    python - "$d" "$v" <<'PY'
import os, sys
d, v = sys.argv[1], sys.argv[2]
root = None
for r, ds, fs in os.walk(os.path.join(d, "bazel-bin")):
    if "app.exe" in fs and "data" in ds: root = r; break
if not root: print(v, "no bundle found"); sys.exit(0)
n = l = 0; disk = full = 0
for r, ds, fs in os.walk(root):
    for f in fs:
        p = os.path.join(r, f); full += os.path.getsize(p)
        if os.path.islink(p): l += 1
        else: n += 1; disk += os.path.getsize(p)
print(f"{v}: bundle {root}: {n} files ({disk / 1e6:.1f} MB), {l} links; {full / 1e6:.1f} MB followed")
for f in sorted(os.listdir(root)): p = os.path.join(root, f); print("   ", f, "->", os.readlink(p) if os.path.islink(p) else os.path.getsize(p))
open(os.environ["RUNNER_TEMP"] + "/bundle-" + v, "w").write(root)
PY
  done
}
starts() { # each side's app.exe starts and is still up after 8 s
  local v
  for v in a b; do
    python - "$(cat "$RUNNER_TEMP/bundle-$v")" "$v" <<'PY' || bad "app $v"
import subprocess, sys, time
p = subprocess.Popen([sys.argv[1] + "/app.exe"], cwd=sys.argv[1], stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
try:
    out, _ = p.communicate(timeout=8); print(sys.argv[2], "app.exe ENDED with", p.returncode, out[-800:]); sys.exit(1)
except subprocess.TimeoutExpired:
    p.kill(); print(sys.argv[2], "app.exe still running after 8 s: started")
PY
  done
}
profiles() { # 8 edits a side, alternating; the bundle action's parts from each profile
  local i v d
  for i in 1 2 3 4 5 6 7 8; do for v in a b; do [ $v = a ] && d="$A" || d="$B"
    bash "$Q/edit.sh" "$d"
    (cd "$d" && bazel build -c dbg //:app --profile="$(cygpath -m "$OUT/p-$v-$i.gz")" --experimental_profile_include_target_label) >"$OUT/p-$v-$i.log" 2>&1 || bad "edit $v $i"
  done; done
  python - "$OUT" <<'PY'
import gzip, json, statistics as st, sys
o = sys.argv[1]; rows = {"a": [], "b": []}
for v in "ab":
    for i in range(1, 9):
        d = json.load(gzip.open(f"{o}/p-{v}-{i}.gz")); ev = d["traceEvents"] if isinstance(d, dict) else d
        X = [e for e in ev if e.get("ph") == "X" and "dur" in e]
        b = [e for e in X if "Bundling" in e.get("name", "")]
        if not b: continue
        s = min(e["ts"] for e in b); t = max(e["ts"] + e["dur"] for e in b)
        inside = [e for e in X if s <= e["ts"] <= t]
        sub = sum(e["dur"] for e in inside if e.get("name") == "subprocess.run") / 1e6
        chk = sum(e["dur"] for e in inside if e.get("name") == "checkOutputs") / 1e6
        ts = [e["ts"] for e in ev if "ts" in e]; wall = (max(e["ts"] + e.get("dur", 0) for e in ev if "ts" in e) - min(ts)) / 1e6
        rows[v].append(((t - s) / 1e6, sub, chk, wall))
for v in "ab":
    r = rows[v]
    print(f"{v}: bundle window " + " ".join(f"{x[0]:.3f}" for x in r))
    print(f"   median: window {st.median(x[0] for x in r):.3f} s, subprocess {st.median(x[1] for x in r):.3f} s, checkOutputs {st.median(x[2] for x in r):.3f} s, profile wall {st.median(x[3] for x in r):.3f} s ({len(r)} edits)")
pairs = list(zip(rows["a"], rows["b"]))
print(f"B lower window in {sum(1 for a, b in pairs if b[0] < a[0])}/{len(pairs)} pairs")
PY
}
timing() {
  ab --name "windows_example -c dbg //:app, a new body edit then the build; A main (copies), B debug bundle links engine, icudtl, assets" --pairs 10 --warmup 1 \
    --prep-a "bash $Q/edit.sh $A" --prep-b "bash $Q/edit.sh $B" --a "cd $A && bazel build -c dbg //:app" --b "cd $B && bazel build -c dbg //:app"
}
SMOKE_LIMIT=100 smoke smoke_; export SECTION_LIMIT=1100
section fill fill
section inspect inspect fill
section starts starts inspect
section profiles profiles fill
section timing timing fill
finish
