#!/usr/bin/env bash
# Item 1 on macOS / Windows: main against fix (p/rl.patch: DartOutlineStable sandboxed, `cp -RL`). Does it build, keep the
# cut-off after a body edit (action-cache checks after the edit), keep outputs byte-identical? Sourced by run.sh.
# Needs: LAB, OUT, V (worktrees), W (workspaces), BZ (bazel with an output base per workspace), py (python), WIN (0/1).
say() { echo "$*" | tee -a "$GITHUB_STEP_SUMMARY"; }
trees() { [ -d "$V/fix" ] && return 0; git -C "$HEAD" worktree add -q --detach "$V/main" HEAD; git -C "$HEAD" worktree add -q --detach "$V/fix" HEAD
  git -C "$V/fix" apply "$LAB/p/rl.patch"; git -C "$V/fix" diff --stat; }
body() { $py "$LAB/body.py" "$@"; } # WS [VALUE]: rewrites l0/p0_0's f1.dart body (random value by default)
kinds() { $py - "$1" <<'P'
import os, sys, collections
c = collections.Counter()
for d, ds, fs in os.walk(sys.argv[1]):
    if ".koutline" in d.replace("\\", "/").split("/")[-1] and not d.endswith(".raw"):
        for f in fs: c["symlink" if os.path.islink(os.path.join(d, f)) else "file"] += 1
print(dict(c))
P
}
sums() { $py - "$1" "$2" <<'P'
import hashlib, os, sys
root, out = sys.argv[1], sys.argv[2]; rows = []
for cfg in os.listdir(root):
    b = os.path.join(root, cfg, "bin")
    if not os.path.isdir(b): continue
    for d, ds, fs in os.walk(b, followlinks=True):
        for f in fs:
            p = os.path.join(d, f); r = os.path.relpath(p, b).replace("\\", "/")
            if any(s in r for s in (".koutline/", ".kmod/")) or r.endswith(".dill"):
                rows.append(f"{hashlib.sha256(open(p, 'rb').read()).hexdigest()}  {r}")
open(out, "w").write("\n".join(sorted(rows)) + "\n"); print(len(rows), "files")
P
}
checks() { $py - "$1" <<'P'
import gzip, json, sys, collections
ev = json.load(gzip.open(sys.argv[1]))["traceEvents"]
k = collections.Counter(" ".join(e.get("name", "").split(" ")[:2]) for e in ev if e.get("cat") == "action dependency checking")
a = collections.Counter(e.get("name", "").split(" ")[0] for e in ev if e.get("cat") == "action processing")
print(f"action-cache checks {sum(k.values())}: " + ", ".join(f"{x} {y}" for x, y in k.most_common(6)) + "; action processing: " + ", ".join(f"{x} {y}" for x, y in a.most_common(6)))
P
}
tiny() { local a rc; trees
  for a in main fix; do gws t$a $a --layers 3 --files 3 --tests 2 --bin; (cd "$W/t$a"; last 3 $BZ test //... //bin:kernel
    say "- $a, published outline entries: $(kinds "$(cd "$W/t$a"; $BZ info output_path 2>/dev/null)")"
    if [ "$WIN" = 0 ]; then rc=0; $BZ clean > /dev/null 2>&1; $BZ test --keep_going --spawn_strategy=sandboxed //... //bin:kernel > "$OUT/sbx-$a.log" 2>&1 || rc=$?
      say "- $a: \`bazel clean; bazel test --spawn_strategy=sandboxed //... //bin:kernel\`: exit $rc; $(grep -E 'cannot be executed|processes|Executed' "$OUT/sbx-$a.log" | awk '!s[$0]++' | head -3 | paste -sd' ' - | cut -c1-400)"; fi
    $BZ shutdown); done; }
cutoff() { local a c=(); trees
  for a in main fix; do gws c$a $a --layers 15 --files 3 --bin; (cd "$W/c$a"; s=$SECONDS; last 1 $BZ build //bin:kernel; say "- $a first build //bin:kernel, 300 libraries: $((SECONDS - s)) s")
    c+=("$a=$py $LAB/body.py $W/c$a;;;cd $W/c$a && $BZ build //bin:kernel"); done
  $py "$LAB/rr.py" "body edit at the bottom (l0/p0_0), 300 libraries, //bin:kernel" 8 1 "${c[@]}"
  for a in main fix; do (cd "$W/c$a"; body "$W/c$a" 424242; $BZ build --profile="$OUT/edit-$a.json.gz" --record_full_profiler_data //bin:kernel > "$OUT/edit-$a.log" 2>&1
    say "- $a, one more body edit: $(grep processes "$OUT/edit-$a.log" | tail -1); $(checks "$OUT/edit-$a.json.gz")"
    say "- $a, published outline entries: $(kinds "$($BZ info output_path 2>/dev/null)")"
    sums "$($BZ info output_path 2>/dev/null)" "$OUT/c$a.sha"; $BZ shutdown); done
  if cmp -s "$OUT/cmain.sha" "$OUT/cfix.sha"; then say "- outputs main = fix: $(wc -l < "$OUT/cmain.sha") files byte-identical (.koutline/, .kmod/, .dill)"
  else say "- outputs main vs fix DIFFER"; diff "$OUT/cmain.sha" "$OUT/cfix.sha" | head -20; return 1; fi; }
