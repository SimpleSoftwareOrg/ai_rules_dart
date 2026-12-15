#!/usr/bin/env bash
# S2 item 2: flutter_kernel_sources(srcs = depset) for the whole-program (profile/release) compile (p/dep.patch): the action
# inputs take the closure depset as a transitive member instead of depset(direct = 61k list), no list copies.
# Arms main, control (= main) and dep. 61k app: analysis after a BUILD edit of pkgs/api_models, release (the changed path)
# and debug (unchanged path), rotation; heap after gc per arm; retained bytes per rule class (allocation tracker, dump --rules);
# Starlark CPU of one release edit per arm. Tiny app: outputs byte-identical, FlutterKernelCompile inputs equal; rules_flutter tests.
# Then item 3's Linux baseline: 200 libraries, modules and outlines rebuilt, execution log per mnemonic (Windows runs the same).
export LAB="$HEAD/.optlab" SMOKE_LIMIT=900 SECTION_LIMIT=1300 JAR="$RUNNER_TEMP/instr.jar"
. "$LAB/lib.sh"; . "$LAB/sections.sh"; export BZ; V="$RUNNER_TEMP/v"; mkdir -p "$V"; ALL="main control dep"
rr() { python3 "$LAB/rr.py" "$@"; }
trees() { [ -d "$V/dep" ] && return 0; local a; for a in $ALL; do git -C "$HEAD" worktree add -q --detach "$V/$a" HEAD; done
  git -C "$V/dep" apply "$LAB/p/dep.patch"; git -C "$V/dep" diff --stat; }
gen61() { [ -e "$HEAD/rules_dart/tools/.bazelversion" ] || cp "$HEAD/rules_dart/.bazelversion" "$HEAD/rules_dart/tools/"
  (cd "$HEAD/rules_dart/tools"; last 1 bazel --output_base="$RUNNER_TEMP/tooling" run //perf:bench -- generate --profile="$1" --repo="$V/main" --out="$2"; bazel --output_base="$RUNNER_TEMP/tooling" shutdown); }
arm() { rm -rf "$WS/$2$3"; cp -a "$1" "$WS/$2$3"; (cd "$WS/$2$3"; { grep -rlF "$V/main" . --include='*.bazel' --include='.bazelrc' --include='*.bazelrc' --include='*.lock' || true; } | xargs -r sed -i "s#$V/main#$V/$3#g"); }
sums() { (cd "$WS/$1"; find -L bazel-out/*/bin -type f \( -name '*.dill' -o -name '*package_config.json' -o -name '*.so' -o -name '*.flutter_inputs' -o -path '*.kmod/*' \) 2>/dev/null | sort | xargs -r sha256sum | sed 's# bazel-out/[^/]*/# #' > "$OUT/$1.sha"); }
# the FlutterKernelCompile actions' inputs (sorted) and argv, config-free
fkc() { (cd "$WS/$1"; $BZ aquery 'mnemonic("FlutterKernelCompile", //app:app)' --output=jsonproto 2>/dev/null) | python3 -c '
import json, sys
d = json.load(sys.stdin); arts = {a["id"]: a["pathFragmentId"] for a in d.get("artifacts", [])}; frag = {f["id"]: f for f in d.get("pathFragments", [])}
def path(i):
    p = []
    while i: f = frag[i]; p.append(f["label"]); i = f.get("parentId")
    return "/".join(reversed(p))
sets = {s["id"]: s for s in d.get("depSetOfFiles", [])}
def files(ids, seen):
    for i in ids:
        if i in seen: continue
        seen.add(i); s = sets[i]; yield from (path(arts[a]) for a in s.get("directArtifactIds", [])); yield from files(s.get("transitiveDepSetIds", []), seen)
for a in d.get("actions", []):
    ins = sorted(set(files(a.get("inputDepSetIds", []), set())))
    print("ACTION", a.get("mnemonic"), len(ins), "inputs"); print("ARGV", " ".join(a.get("arguments", []))); print("\n".join(ins))' > "$OUT/fkc-$1.txt"; head -1 "$OUT/fkc-$1.txt"; }
tiny() { local a rc=0; trees; gen61 app61k-tiny "$RUNNER_TEMP/tiny"
  for a in main dep; do arm "$RUNNER_TEMP/tiny" t $a; (cd "$WS/t$a"; last 2 $BZ build //app:app; last 2 $BZ build -c dbg //app:app); sums t$a; say "- t$a FlutterKernelCompile: $(fkc t$a)"; (cd "$WS/t$a"; $BZ shutdown); done
  if cmp -s <(grep -v flutter_inputs "$OUT/tmain.sha") <(grep -v flutter_inputs "$OUT/tdep.sha"); then say "- tiny app outputs main = dep: $(grep -vc flutter_inputs "$OUT/tmain.sha") files byte-identical (.dill, package configs, .so, .kmod)"; else say "- tiny outputs DIFFER"; { diff "$OUT/tmain.sha" "$OUT/tdep.sha" || true; } | head -20; rc=1; fi
  for a in main dep; do (cd "$WS/t$a"; find -L bazel-out/*/bin -name '*.flutter_inputs' | sort | while read -r m; do echo "== ${m#bazel-out/*/}"; sort -u "$m"; echo "lines $(wc -l < "$m"), distinct $(sort -u "$m" | wc -l)"; done) > "$OUT/manifests-$a.txt"; done
  grep -h '^lines' "$OUT/manifests-main.txt" "$OUT/manifests-dep.txt" | paste -sd' ' - | sed 's/^/- manifest lines main, dep: /' | tee -a "$GITHUB_STEP_SUMMARY"; sed -i '/^lines /d' "$OUT"/manifests-*.txt
  say "- declared-inputs manifests (.flutter_inputs): $(grep -c '^== ' "$OUT/manifests-main.txt") files; bytes $(grep flutter_inputs "$OUT/tmain.sha" | cut -c1-12 | paste -sd, -) vs $(grep flutter_inputs "$OUT/tdep.sha" | cut -c1-12 | paste -sd, -); same distinct lines (another order, the depset drops the entrypoint's second line): $(cmp -s "$OUT/manifests-main.txt" "$OUT/manifests-dep.txt" && echo yes || echo NO)"
  cmp -s "$OUT/manifests-main.txt" "$OUT/manifests-dep.txt" || { { diff "$OUT/manifests-main.txt" "$OUT/manifests-dep.txt" || true; } | head -10; rc=1; }
  if cmp -s <(sed 's#bazel-out/[^/]*/#bazel-out/X/#g' "$OUT/fkc-tmain.txt") <(sed 's#bazel-out/[^/]*/#bazel-out/X/#g' "$OUT/fkc-tdep.txt"); then say "- FlutterKernelCompile inputs and argv equal"
  else say "- FlutterKernelCompile inputs/argv differ (first lines):"; { diff <(sed 's#bazel-out/[^/]*/#bazel-out/X/#g' "$OUT/fkc-tmain.txt") <(sed 's#bazel-out/[^/]*/#bazel-out/X/#g' "$OUT/fkc-tdep.txt") || true; } | head -8 | tee -a "$GITHUB_STEP_SUMMARY"; fi
  return $rc; }
app61() { local a c=() d=() lf=pkgs/api_models/BUILD.bazel; trees; gen61 app61k "$RUNNER_TEMP/a61"
  for a in $ALL; do arm "$RUNNER_TEMP/a61" x $a; (cd "$WS/x$a"; last 1 $BZ build --nobuild //app:app; last 1 $BZ build -c dbg --nobuild //app:app)
    c+=("$a=echo '# e '\$RANDOM >> $WS/x$a/$lf;;;cd $WS/x$a && $BZ build --nobuild //app:app")
    d+=("$a=echo '# e '\$RANDOM >> $WS/x$a/$lf;;;cd $WS/x$a && $BZ build -c dbg --nobuild //app:app"); done
  rr "analysis after a BUILD edit of api_models, 61k app, release (changed path)" 24 2 "${c[@]}"
  rr "analysis after a BUILD edit of api_models, 61k app, debug (unchanged path)" 10 1 "${d[@]}"
  for a in $ALL; do (cd "$WS/x$a"; say "- $a heap after gc (both configurations analysed, same server age): $($BZ info used-heap-size-after-gc 2>/dev/null)"
    echo "# p" >> $lf; $BZ build --nobuild --starlark_cpu_profile="$OUT/rel-$a.pprof.gz" //app:app > /dev/null 2>&1; python3 "$LAB/pp.py" "$OUT/rel-$a.pprof.gz" 40 > "$OUT/rel-$a.pp.txt" 2>&1 || true
    say "  $a Starlark CPU, one release edit: $(grep -iE '^total|samples' "$OUT/rel-$a.pp.txt" | head -1); $(grep -E 'flutter_kernel_compile_action|_compile_full_kernel|_kernel_action_inputs|in_place_roots|_write_kernel_manifest|_run_kernel_action' "$OUT/rel-$a.pp.txt" | head -8 | tr -s ' ' | paste -sd';' -)"
    $BZ shutdown); done; }
tracked() { local a T; curl -fsSL -o "$JAR" https://repo1.maven.org/maven2/com/google/code/java-allocation-instrumenter/java-allocation-instrumenter/3.3.4/java-allocation-instrumenter-3.3.4.jar
  for a in main dep; do (cd "$WS/x$a"; T=(bazel --output_user_root="$RUNNER_TEMP/bz" --output_base="$RUNNER_TEMP/ob-track-$a" --host_jvm_args=-javaagent:"$JAR" --host_jvm_args=-DRULE_MEMORY_TRACKER=1)
    last 1 "${T[@]}" build --nobuild //app:app; say "- $a release //app:app with the tracker: heap after gc $("${T[@]}" info used-heap-size-after-gc 2>/dev/null)"
    "${T[@]}" dump --rules > "$OUT/rules-$a.txt" 2>&1 || true; { echo "#### dump --rules, $a"; echo '```'; head -30 "$OUT/rules-$a.txt"; echo '```'; } | tee -a "$GITHUB_STEP_SUMMARY"
    "${T[@]}" shutdown); done
  python3 - "$OUT/rules-main.txt" "$OUT/rules-dep.txt" <<'P' | tee -a "$GITHUB_STEP_SUMMARY"
import re, sys
def rows(f):
    r = {}
    for l in open(f):
        p = l.split()
        if len(p) >= 4 and p[1].isdigit(): r[p[0]] = [int(x.replace(",", "")) for x in p[1:] if x.replace(",", "").isdigit()]
    return r
a, b = rows(sys.argv[1]), rows(sys.argv[2])
print("\n| rule class | main (count, actions, bytes...) | dep | bytes change |\n|---|---|---|---|")
for k in sorted(set(a) | set(b), key=lambda k: -(a.get(k, [0, 0, 0])[2:3] or [0])[0]):
    x, y = a.get(k, []), b.get(k, [])
    if x != y or "flutter" in k: print(f"| {k} | {x} | {y} | {(y[2] - x[2]) if len(x) > 2 and len(y) > 2 else '?'} |")
P
}
tests() { local rc=0; cd "$V/dep/rules_flutter"; $BZ test --keep_going --test_output=errors -- //flutter/tests:all > "$OUT/tests-flutter.log" 2>&1 || rc=$?
  grep -E "^//.*(FAILED|NO STATUS)|Executed|ERROR" "$OUT/tests-flutter.log" | head -30 || true; $BZ shutdown; return $rc; }
w200() { local i; trees; ws w "$V/main" --layers 10 --files 3 --bin; cd "$WS/w"; last 2 $BZ build //bin:kernel
  for i in 1 2 3; do bash "$LAB/wipe.sh" "$WS/w" -v; s=$SECONDS; $BZ build --execution_log_json_file="$OUT/w200-$i.json" --profile="$OUT/w200-$i.json.gz" //bin:kernel > "$OUT/w200-$i.log" 2>&1
    say "- linux 200 libraries, modules and outlines rebuilt, round $i: $((SECONDS - s)) s; $(grep processes "$OUT/w200-$i.log" | tail -1)"; done
  python3 "$LAB/wlog.py" "$OUT/w200-3.json" "Linux, 200 libraries, round 3" | tee -a "$GITHUB_STEP_SUMMARY"; $BZ shutdown; }
smoke tiny
section app61 app61
section tracked tracked app61
section w200 w200
section tests tests
finish
