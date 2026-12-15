#!/usr/bin/env bash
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
st() { find "$1"/bazel-bin/l0/p0_0/ -path '*koutline*' -type f -printf '%P ino=%i ctime=%C@ mtime=%T@\n' 2>/dev/null | sort; }
acent() { $BZ dump --action_cache 2>/dev/null | grep -A12 -E 'p0_0\.koutline[^.]' | head -40 || true; }
round() { "$RUNNER_TEMP/body.sh" "$WS/$1"; $BZ build $2 //bin:kernel > "$OUT/$1-$3.log" 2>&1; echo "$(procs "$OUT/$1-$3.log")"; }
diag1() { local v=$1 fl=$2 tag=$3 w=d$1$3
  ws $w "$(tree $v)" --layers 5 --files 3 --bin; cd "$WS/$w"; last 1 $BZ build $fl //bin:kernel; round $w "$fl" warm > /dev/null
  { echo "### $v $tag ($fl)"; echo '```'; st "$WS/$w" > "$OUT/$w-st1"; acent > "$OUT/$w-ac1"
    echo "edit 1: $(round $w "$fl" e1)"; st "$WS/$w" > "$OUT/$w-st2"; acent > "$OUT/$w-ac2"
    echo "edit 2: $(round $w "$fl" e2)"
    echo "-- stat diff (before, after edit 1)"; diff "$OUT/$w-st1" "$OUT/$w-st2" | head -20 || true
    echo "-- action cache entry diff"; diff "$OUT/$w-ac1" "$OUT/$w-ac2" | head -30 || true
    echo "-- entry after"; head -14 "$OUT/$w-ac2"; echo '```'; } 2>&1 | tee -a "$GITHUB_STEP_SUMMARY"; $BZ shutdown; }
diag() { git -C "$HEAD" worktree add -q --detach "$(tree B)" HEAD; git -C "$(tree B)" apply "$LAB/p/sbx.patch"
  diag1 A "" std; diag1 B "" std
  diag1 A "--noexperimental_action_cache_store_output_metadata" nometa || true; diag1 B "--noexperimental_action_cache_store_output_metadata" nometa || true
  diag1 B "--spawn_strategy=processwrapper-sandbox" pws || true; }
section diag diag
