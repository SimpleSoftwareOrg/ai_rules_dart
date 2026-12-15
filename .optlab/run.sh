#!/usr/bin/env bash
# Debug desktop bundle: main copies the engine library, icudtl.dat and every flutter_assets file into the bundle tree on each debug
# edit (the kernel changes), and Bazel hashes the copies again. B links the files that do not change with the code (absolute links to
# the files the inputs resolve to) and copies only kernel_blob.bin and the runner. e2e/linux_example `-c dbg //:app`, body edits.
set -euo pipefail
. "$GITHUB_WORKSPACE/head/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
MODE=$(cat "$HEAD/.optlab/mode")
E="$HEAD/.optlab/eprof.py"; WS=rules_flutter/e2e/linux_example; IT=rules_flutter/e2e/integration_linux
A="$BASE/$WS"; B="$HEAD/$WS"
userrc() { # DIR OB: the lab's lines: an output base per side, one download cache
  printf 'startup --output_base=%s\ncommon --repository_cache=%s/rc\ncommon --noshow_progress\n' "$2" "$SCR" >"$1/.bazelrc.user"; cat "$1/.bazelrc.user"; }
cat >"$SCR/edit.sh" <<'EOF'
f="$1/lib/main.dart"; n=$(date +%s%N); perl -pi -e "s/'Hello from rules_flutter![^']*'/'Hello from rules_flutter! $n'/" "$f"; grep -q "$n" "$f"
EOF
smoke_() {
  python3 -m py_compile "$E" "$AB"; bash -n "$HEAD/.optlab/run.sh"
  say "$(uname -sr); $(nproc) CPUs; $(free -g | awk '/Mem/{print $2" GB"}'); free disk $(df -m "$SCR" | awk 'NR==2{print $4}') MB; mode $MODE"
  git -C "$HEAD" diff --stat "$(git -C "$BASE" rev-parse HEAD)" HEAD -- rules_flutter | tail -3
}
fill() {
  userrc "$A" "$SCR/ob-a"; userrc "$B" "$SCR/ob-b"
  (cd "$A" && last 4 bazel build -c dbg //:app) || { bad "A does not build"; return 1; }
  (cd "$B" && last 4 bazel build -c dbg //:app) || { bad "B does not build"; return 1; }
  apart "$A" "$B"
}
bundle_of() { (cd "$1" && bazel cquery -c dbg --output=files //:app 2>/dev/null | grep -v '\.sh$' | head -5); }
inspect() { # what the two bundles hold, and whether the runner finds the engine
  local v d f
  for v in a b; do [ $v = a ] && d="$A" || d="$B"
    echo "== $v: $(bundle_of "$d" | tr '\n' ' ')"
    for f in $(bundle_of "$d"); do
      [ -d "$d/$f" ] || continue
      (cd "$d/$f" && find . -printf '%y %s %p -> %l\n' | sort -k3 | head -40)
      say "$v: bundle $f: $(du -sm "$d/$f" | cut -f1) MB on disk, $(du -smL "$d/$f" | cut -f1) MB followed, $(find "$d/$f" -type l | wc -l) links, $(find "$d/$f" -type f | wc -l) files"
      local exe; exe=$(find "$d/$f" -maxdepth 1 -type f -perm -u+x | head -1)
      [ -z "$exe" ] || { echo "ldd $exe:"; ldd "$exe" | grep -E 'flutter|not found' || true; }
    done
  done
}
timing() {
  ab --name "linux_example -c dbg //:app, a new body edit then the build; A main (copies), B debug bundle links engine, icudtl, assets" --pairs 12 --warmup 2 \
    --prep-a "bash $SCR/edit.sh $A" --prep-b "bash $SCR/edit.sh $B" --a "cd $A && bazel build -c dbg //:app" --b "cd $B && bazel build -c dbg //:app"
}
profiles() { # 5 profiled edits per side: the bundle action's own time, and the edit's critical path
  local v d i
  for v in a b; do [ $v = a ] && d="$A" || d="$B"
    for i in 1 2 3 4 5; do
      bash "$SCR/edit.sh" "$d"
      (cd "$d" && bazel build -c dbg //:app --profile="$OUT/prof-$v-$i.gz" --experimental_profile_include_target_label) >"$OUT/prof-$v-$i.log" 2>&1 || bad "profiled edit $v $i"
      python3 "$E" "$OUT/prof-$v-$i.gz" detail >"$OUT/prof-$v-$i.json" 2>"$OUT/prof-$v-$i.txt" || true
      echo "$v $i: $(python3 -c "import json;d=json.load(open('$OUT/prof-$v-$i.json'));print(d['wall'],'s wall, cp',d['cp_s'],[m for m in d['mnemonics'] if 'Bundle' in m[0]], d['cp_top'][:3])")"
    done
  done
  for v in a b; do
    say "$v: FlutterLinuxBundle per edit (s): $(for i in 1 2 3 4 5; do python3 -c "import json;d=json.load(open('$OUT/prof-$v-$i.json'));print([m[2] for m in d['mnemonics'] if m[0]=='FlutterLinuxBundle'][0] if any(m[0]=='FlutterLinuxBundle' for m in d['mnemonics']) else '-')"; done | tr '\n' ' ')"
  done
  # Bazel's own work after the action: the tree's files are digested. Show the profile events around the bundle action.
  python3 - "$OUT/prof-a-5.gz" "$OUT/prof-b-5.gz" <<'PY'
import gzip, json, sys
for p in sys.argv[1:]:
    d = json.load(gzip.open(p)); ev = d["traceEvents"] if isinstance(d, dict) else d
    X = [e for e in ev if e.get("ph") == "X" and "dur" in e]
    b = [e for e in X if "Bundling" in e.get("name", "")]
    if not b: print(p, "no bundle event"); continue
    s = min(e["ts"] for e in b); t = max(e["ts"] + e["dur"] for e in b)
    near = sorted([e for e in X if e["ts"] >= s - 1000 and e["ts"] <= t + 300000 and e["dur"] > 2000], key=lambda e: e["ts"])
    print(p.split("/")[-1], "bundle window %.3f s" % ((t - s) / 1e6))
    for e in near[:40]: print("   %+8.3f %7.3f s %-28s %s" % ((e["ts"] - s) / 1e6, e["dur"] / 1e6, e.get("cat", "")[:28], e.get("name", "")[:90]))
PY
}
starts() { # the debug bundle runs: e2e/integration_linux's test under Xvfb, in debug, on both sides
  local v d
  for v in a b; do [ $v = a ] && d="$BASE/$IT" || d="$HEAD/$IT"
    userrc "$d" "$SCR/ob-i$v"
    (cd "$d" && last 15 bazel test -c dbg --test_output=errors //...) || bad "integration_linux -c dbg on $v"
    (cd "$d" && bazel shutdown) || true
  done
}
same_tests() { # linux_example's own tests (verify_linux_bundle_test reads the bundle) under -c dbg, both sides
  local v d
  for v in a b; do [ $v = a ] && d="$A" || d="$B"
    (cd "$d" && last 12 bazel test -c dbg --test_output=errors //...) || bad "linux_example tests -c dbg on $v"
  done
}
unit() { tests_ab bundle rules_flutter "//flutter/private/tools/..." 'bundle_app_test'; }
contents() { # the two debug bundles hold the same bytes when B's links are followed; the release bundles are the same files
  local fa fb; fa="$A/$(bundle_of "$A" | head -1)"; fb="$B/$(bundle_of "$B" | head -1)"
  if diff -r "$fa" "$fb" >"$OUT/bundle.diff" 2>&1; then say "debug bundles, links followed: identical ($(find "$fa" -type f | wc -l) files)"; else bad "debug bundles differ"; head -20 "$OUT/bundle.diff"; fi
  (cd "$A" && last 2 bazel build //:app) && (cd "$B" && last 2 bazel build //:app) || { say "release app does not build (#809?)"; return 0; }
}
SMOKE_LIMIT=100 smoke smoke_; export SECTION_LIMIT=900
# fill and contents passed in 49475622381; only the unit section again

section unit unit
finish
