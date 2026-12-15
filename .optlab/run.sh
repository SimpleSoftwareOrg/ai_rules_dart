#!/usr/bin/env bash
# E44 (E42 found the cause: sandboxed, `cp -R` copies the raw outline's staged SYMLINKS, so the published files are symlinks
# to the raw files and their Skyframe value carries the raw files' ctime/inode, renewed by every body edit -> dependants
# re-checked). Fix B2 = sandboxed copy with `cp -RL` (p/sbx2.patch, Dart and Flutter). On #853's prototype (A = pm-gen,
# no-sandbox copy); B = sandboxed `cp -R` (p/sbx.patch). Body-edit cut-off (A/B/B2), action-cache checks, file types,
# all modules rebuilt (A/B2), first -c opt after a mapped fastbuild (A/B2), --spawn_strategy=sandboxed, tests of B2.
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
tiny() { local v rc
  git -C "$HEAD" worktree add -q --detach "$(tree B)" HEAD; git -C "$(tree B)" apply "$LAB/p/sbx.patch"
  git -C "$HEAD" worktree add -q --detach "$(tree B2)" HEAD; git -C "$(tree B2)" apply "$LAB/p/sbx2.patch"
  for v in A B B2; do ws t$v "$(tree $v)" --layers 3 --files 3 --tests 2 --bin; (cd "$WS/t$v"; last 3 $BZ test //... //bin:kernel
      say "- $v published outline entries: $(find bazel-bin/ -path '*.koutline/*' -printf '%y\n' | sort | uniq -c | paste -sd' ' -) (f = file, l = symlink)")
    if [ $v != B ]; then rc=0; (cd "$WS/t$v"; chmod -R u+w bazel-bin/ 2>/dev/null || true; rm -rf bazel-bin/l* bazel-bin/bin; $BZ build --spawn_strategy=sandboxed //bin:kernel > "$OUT/sbx-$v.log" 2>&1) || rc=$?
      say "- $v: \`build --spawn_strategy=sandboxed //bin:kernel\` after its modules were deleted: exit $rc; $(grep -E 'cannot be executed|processes' "$OUT/sbx-$v.log" | head -2 | paste -sd' ' - | cut -c1-300)"; fi
    (cd "$WS/t$v"; $BZ shutdown); done; }
cutoff() { local v c=()
  for v in A B B2; do ws e$v "$(tree $v)" --layers 25 --files 3 --bin; (cd "$WS/e$v"; last 1 $BZ build //bin:kernel)
    c+=("$v=$RUNNER_TEMP/body.sh $WS/e$v;;;cd $WS/e$v && $BZ build //bin:kernel"); done
  python3 "$LAB/rr.py" "body edit at the bottom, 500 libraries, //bin:kernel" 12 2 "${c[@]}"
  for v in A B B2; do (cd "$WS/e$v"; "$RUNNER_TEMP/body.sh" "$WS/e$v"; $BZ build --profile="$OUT/edit-$v.json.gz" --record_full_profiler_data //bin:kernel > "$OUT/edit-$v.log" 2>&1
    say "- $v, one more body edit: $(procs "$OUT/edit-$v.log"); $(python3 - "$OUT/edit-$v.json.gz" <<'P'
import gzip, json, sys, collections
ev = json.load(gzip.open(sys.argv[1]))["traceEvents"]; c = collections.Counter(e.get("name", "").split(" ")[0] for e in ev if e.get("cat") == "action processing")
print("action processing events: " + ", ".join(f"{k} {v}" for k, v in c.most_common(6)))
k = collections.Counter(" ".join(e.get("name", "").split(" ")[:2]) for e in ev if e.get("cat") == "action dependency checking")
print("; action-cache checks: " + ", ".join(f"{a} {b}" for a, b in k.most_common(8)))
P
)"; $BZ shutdown); done; }
rebuild() { local v c=()
  for v in A B2; do ws r$v "$(tree $v)" --layers 15 --files 3 --bin; (cd "$WS/r$v"; last 1 $BZ build //bin:kernel)
    c+=("$v=cd $WS/r$v && { chmod -R u+w bazel-bin/ 2>/dev/null; rm -rf bazel-bin/l* bazel-bin/bin; };;;cd $WS/r$v && $BZ build //bin:kernel"); done
  python3 "$LAB/rr.py" "all modules and outlines rebuilt (outputs deleted), 300 libraries, //bin:kernel" 8 1 "${c[@]}"
  for v in A B2; do (cd "$WS/r$v"; chmod -R u+w bazel-bin/ 2>/dev/null || true; rm -rf bazel-bin/l* bazel-bin/bin); cpu "rebuild once more, $v" "cd $WS/r$v && $BZ build //bin:kernel"
    (cd "$WS/r$v"; find -L bazel-bin/l* bazel-bin/bin -type f \( -path '*.koutline/*' -o -path '*.kmod/*' -o -name '*.dill' \) | sort | xargs sha256sum > "$OUT/r$v.sha"; $BZ shutdown); done
  say "- outputs A vs B2: $(cmp -s "$OUT/rA.sha" "$OUT/rB2.sha" && echo "identical ($(wc -l < "$OUT/rA.sha") files)" || echo DIFFER)"; }
mapped() { local v c=()
  for v in A B2; do ws m$v "$(tree $v)" --layers 15 --files 3 --bin; mapws m$v $v
    (cd "$WS/m$v"; $BZ build --config=map --disk_cache="$RUNNER_TEMP/dc-$v" //bin:kernel > "$OUT/map-fb-$v.log" 2>&1 || { tail -60 "$OUT/map-fb-$v.log"; exit 1; }; say "- $v mapped fastbuild: $(procs "$OUT/map-fb-$v.log")")
    c+=("$v=rm -rf $RUNNER_TEMP/dcr-$v && cp -a $RUNNER_TEMP/dc-$v $RUNNER_TEMP/dcr-$v && cd $WS/m$v && $BZ clean;;;cd $WS/m$v && $BZ build --config=map -c opt --disk_cache=$RUNNER_TEMP/dcr-$v //bin:kernel"); done
  python3 "$LAB/rr.py" "first -c opt build after a mapped fastbuild, one disk cache, 300 libraries" 6 1 "${c[@]}"
  for v in A B2; do (cd "$WS/m$v"; $BZ clean; rm -rf "$RUNNER_TEMP/dcr-$v"; cp -a "$RUNNER_TEMP/dc-$v" "$RUNNER_TEMP/dcr-$v"
    $BZ build --config=map -c opt --disk_cache="$RUNNER_TEMP/dcr-$v" --execution_log_json_file="$OUT/x-$v.json" //bin:kernel > "$OUT/map-opt-$v.log" 2>&1; say "- $v -c opt: $(procs "$OUT/map-opt-$v.log")"; $BZ shutdown); done
  python3 - "$OUT/x-A.json" "$OUT/x-B.json" <<'P' | tee -a "$GITHUB_STEP_SUMMARY"
import collections, sys, os
sys.path.insert(0, os.environ["LAB"]); from keys import spawns, norm
print("\n| mnemonic | spawns A | ran A | spawns B2 | ran B2 |\n|---|---|---|---|---|")
c = {}
for k, f in zip(["A", "B"], sys.argv[1:]):
    c[k] = collections.defaultdict(collections.Counter)
    for e in spawns(f):
        n = norm(e); c[k][n["m"]]["s"] += 1; c[k][n["m"]]["ran"] += not n["hit"]
for m in sorted(set(c["A"]) | set(c["B"]), key=lambda m: -c["A"][m]["ran"]):
    print(f"| {m} | {c['A'][m]['s']} | {c['A'][m]['ran']} | {c['B'][m]['s']} | {c['B'][m]['ran']} |")
P
}
tests() { local rc=0; cd "$(tree B2)/rules_dart"; $BZ test --keep_going --test_output=errors -- //dart/tests:all > "$OUT/tests-dart.log" 2>&1 || rc=$?
  grep -E "^//.*(FAILED|NO STATUS)|Executed|ERROR" "$OUT/tests-dart.log" | head -30 || true; $BZ shutdown
  cd "$(tree B2)/rules_flutter"; $BZ test --keep_going --test_output=errors -- //flutter/tests:unused_inputs_test > "$OUT/tests-flutter.log" 2>&1 || rc=$?
  grep -E "^//.*(FAILED|NO STATUS)|Executed|ERROR" "$OUT/tests-flutter.log" | head -30 || true; $BZ shutdown; return $rc; }
smoke tiny
section cutoff cutoff
section rebuild rebuild
section mapped mapped
section tests tests
finish
