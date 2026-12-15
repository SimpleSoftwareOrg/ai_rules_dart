#!/usr/bin/env bash
# E41 (E40 found: published outline untouched in B, output-metadata flag and processwrapper-sandbox change nothing) WHICH actions does B re-check after a body edit, and does a dependant declare the raw outline?
# E40 why does a sandboxed outline copy (B, p/sbx.patch) lose the cut-off that the no-sandbox copy (A) keeps (E36: 401 vs 4
# action-cache checks after a body edit)? 100 libraries; per arm: inode/ctime/mtime of the edited library's published and raw
# outline and of its action-cache entry before and after a body edit; the same with the action cache's output metadata off.
export LAB="$HEAD/.optlab" SMOKE_LIMIT=900 SECTION_LIMIT=1100
. "$LAB/lib.sh"; . "$LAB/sections.sh"; export BZ
MAPX='DartLinkCheck|DartModuleCompilerKernel|DartModuleCompilerSnapshot|DartTestRunnerSnapshot'
tree() { case $1 in A) echo "$HEAD" ;; *) echo "$RUNNER_TEMP/arm-$1" ;; esac; }
mapws() { local x=$MAPX; [ "$2" = A ] && x="$x|DartOutlineStable"
  printf '%s\n' 'common:map --experimental_output_paths=strip' "common:map --modify_execution_info=^(?!($x)\$)Dart.*\$=+supports-path-mapping" >> "$WS/$1/.bazelrc"; }
cat > "$RUNNER_TEMP/body.sh" <<'B'
#!/usr/bin/env bash
sed -i -E "s/x \+ [0-9]+;/x + $RANDOM$RANDOM;/" "$1/l0/p0_0/lib/src/f1.dart"
B
chmod +x "$RUNNER_TEMP/body.sh"
procs() { grep -E "processes" "$1" | tail -1 || true; }
chk() { python3 - "$1" <<'P'
import gzip, json, sys, collections
ev = json.load(gzip.open(sys.argv[1]))["traceEvents"]
for cat in sorted({e.get("cat", "") for e in ev if "action" in e.get("cat", "")}):
    xs = [e for e in ev if e.get("cat") == cat]
    c = collections.Counter((e.get("name", "").split(" ")[0], (e.get("args") or {}).get("target", "")[:40]) for e in xs)
    print(f"{cat}: {len(xs)}; " + "; ".join(f"{m} {t} x{n}" for (m, t), n in c.most_common(12)))
P
}
diag1() { local v=$1 w=d$1
  ws $w "$(tree $v)" --layers 5 --files 3 --bin; cd "$WS/$w"; last 1 $BZ build //bin:kernel; "$RUNNER_TEMP/body.sh" "$WS/$w"; $BZ build //bin:kernel > /dev/null 2>&1
  "$RUNNER_TEMP/body.sh" "$WS/$w"; $BZ build --profile="$OUT/$w.json.gz" --experimental_profile_include_target_label --explain="$OUT/$w.explain" --verbose_explanations //bin:kernel > "$OUT/$w.log" 2>&1
  { echo "### $v"; echo '```'; procs "$OUT/$w.log"; chk "$OUT/$w.json.gz"; echo "-- explain"; head -30 "$OUT/$w.explain"
    echo "-- inputs of l1/p1_0's compile naming p0_0"; $BZ aquery 'mnemonic("DartKernel", //l1/p1_0:p1_0)' --output=text 2>/dev/null | grep -oE '[^ ,\[]*p0_0[^ ,\]]*' | sort -u | head -12 || true
    echo "-- action cache dump (head, format)"; $BZ dump --action_cache 2>/dev/null | grep -B2 -A10 'p0_0.koutline' | head -40 || true; echo '```'; } 2>&1 | tee -a "$GITHUB_STEP_SUMMARY"; $BZ shutdown; }
diag() { git -C "$HEAD" worktree add -q --detach "$(tree B)" HEAD; git -C "$(tree B)" apply "$LAB/p/sbx.patch"; diag1 A; diag1 B; }
section diag diag
