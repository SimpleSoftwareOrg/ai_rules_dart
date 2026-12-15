#!/usr/bin/env bash
# E34: E29 again with #763 in every arm: does #764, #767 or #768 add anything on top of it? base p763 = c2 + #763.
# E29 (item 4 of the fourth L1 agent): which of #763, #764, #767, #768 made the OLD set's edit gains on dart.body.500k and dart.api.500k,
# which the new set (combined2: #368, #747, #787+#762, #807, #817, #834, #760 aspect) no longer shows. Arms, equal server age:
# c2 = combined2 (5e7efb544), c2 + each patch alone, all4 = c2 + the four (this branch). Patches are the combined branch's own.
export LAB="$HEAD/.optlab" SMOKE_LIMIT=900 SECTION_LIMIT=1500
. "$LAB/lib.sh"; . "$LAB/sections.sh"; export BZ; V="$RUNNER_TEMP/v"; mkdir -p "$V"; C2=5e7efb544
ARMS="p763 q764 q767 q768 all4"
rr() { python3 "$LAB/rr.py" "$@"; }
mem() { say "- memory: $(free -m | awk '/Mem:/ {print $3 " MB used, " $7 " MB available"}')"; }
trees() { local n; git -C "$HEAD" worktree add -q --detach "$V/c2" $C2; ln -s "$HEAD" "$V/all4"
  git -C "$HEAD" worktree add -q --detach "$V/p763" $C2; git -C "$V/p763" apply "$LAB/rot/763.patch"
  for n in 764 767 768; do git -C "$HEAD" worktree add -q --detach "$V/q$n" $C2; git -C "$V/q$n" apply "$LAB/rot/763.patch"; git -C "$V/q$n" apply "$LAB/rot/$n.patch"; echo "q$n: $(git -C "$V/q$n" diff --stat | tail -1)"; done
  ws s1 "$V/c2" --layers 2 --tests 2 --bin; ws s2 "$V/all4" --layers 2 --tests 2 --bin; for n in s1 s2; do (cd "$WS/$n"; last 3 $BZ test //...; $BZ shutdown); done
  [ -e "$HEAD/rules_dart/tools/.bazelversion" ] || cp "$HEAD/rules_dart/.bazelversion" "$HEAD/rules_dart/tools/"
  (cd "$HEAD/rules_dart/tools"; last 1 bazel --output_base="$RUNNER_TEMP/tooling" run //perf:bench -- generate --libraries=2000 --lines=500000 --package-test --repo="$V/c2" --out="$WS/gen"; bazel --output_base="$RUNNER_TEMP/tooling" shutdown)
  grep -rlF "$V/c2" "$WS/gen" --include='*.bazel' --include='.bazelrc' --include='*.bazelrc' --include='*.lock' | tee "$OUT/named.txt"; [ -s "$OUT/named.txt" ]; }
T=//tests:t0_test
cold() { local a; for a in $ARMS; do cp -a "$WS/gen" "$WS/k$a"; (cd "$WS/k$a"; { grep -rlF "$V/c2" . --include='*.bazel' --include='.bazelrc' --include='*.bazelrc' --include='*.lock' || true; } | xargs -r sed -i "s#$V/c2#$V/$a#g"
    grep -F "$V/$a" MODULE.bazel | head -1); cpu "cold build of $T, bench 500k graph, $a (one disk cache for the cold builds only)" "cd $WS/k$a && $BZ build --disk_cache=$RUNNER_TEMP/dc-cold $T"; done; mem; }
edits() { local a k c; for k in body api; do c=(); for a in $ARMS; do c+=("$a=python3 $LAB/edit.py $WS/k$a/l0/p0_0/lib/x.dart $k;;;cd $WS/k$a && $BZ build $T"); done; rr "dart.$k.500k" 12 3 "${c[@]}"; done; mem
  for a in p763 all4; do (cd "$WS/k$a"; python3 "$LAB/edit.py" l0/p0_0/lib/x.dart body; $BZ build --execution_log_json_file="$OUT/x-body-$a.json" $T 2>&1 | grep processes | sed "s/^/- body edit, $a: /" | tee -a "$GITHUB_STEP_SUMMARY"
    python3 "$LAB/edit.py" l0/p0_0/lib/x.dart api; $BZ build --execution_log_json_file="$OUT/x-api-$a.json" $T 2>&1 | grep processes | sed "s/^/- api edit, $a: /" | tee -a "$GITHUB_STEP_SUMMARY"); done
  python3 - "$OUT"/x-*-p763.json "$OUT"/x-*-all4.json <<'P' | tee -a "$GITHUB_STEP_SUMMARY"
import collections, json, os, sys
def spawns(path):
    t = open(path).read(); d = json.JSONDecoder(); i = 0; out = []
    while True:
        while i < len(t) and t[i] in " \n\r\t": i += 1
        if i >= len(t): return out
        e, i = d.raw_decode(t, i); out.append(e)
for f in sys.argv[1:]:
    c = collections.Counter(); w = collections.Counter()
    for e in spawns(f):
        m = e.get("mnemonic", "?"); c[m] += 1; wt = (e.get("metrics") or {}).get("executionWallTime", "0s")
        w[m] += float(wt.rstrip("s")) if isinstance(wt, str) else 0.0
    print(f"- {os.path.basename(f)}: " + ", ".join(f"{m} {n} ({w[m]:.2f} s)" for m, n in c.most_common()))
P
  for a in $ARMS; do (cd "$WS/k$a" && $BZ shutdown); done; }
smoke trees
section cold cold
section edits edits cold
finish
