#!/usr/bin/env bash
# E22, Flutter part: rules_flutter's modules publish their outlines through the module compiler's worker (B), as rules_dart's
# libraries do on #834's branch (A = b82447b55: #834 as proposed, E21 for Dart and Flutter, E22 for Dart). Flutter app of 300 libraries, -c dbg.
export LAB="$HEAD/.optlab" SMOKE_LIMIT=900 SECTION_LIMIT=1100
. "$LAB/lib.sh"; . "$LAB/sections.sh"; export BZ RA="$RUNNER_TEMP/armA"
git -C "$HEAD" worktree add --detach "$RA" b82447b55 > /dev/null 2>&1 || true
v() { [ "$1" = A ] && echo "$RA" || echo "$HEAD"; }
gen() { [ -e "$HEAD/rules_dart/tools/.bazelversion" ] || cp "$HEAD/rules_dart/.bazelversion" "$HEAD/rules_dart/tools/"; local s
  for s in A B; do (cd "$HEAD/rules_dart/tools"; last 1 bazel --output_base="$RUNNER_TEMP/tooling" run //perf:bench -- generate --libraries=300 --lines=30000 --flutter --repo="$(v $s)" --out="$WS/f$s"); done
  (cd "$HEAD/rules_dart/tools"; bazel --output_base="$RUNNER_TEMP/tooling" shutdown)
  for s in A B; do (cd "$WS/f$s"; s0=$SECONDS; last 3 $BZ build -c dbg //app:app; say "- first build $s: $((SECONDS - s0)) s"); done; }
sums() { (cd "$WS/f$1"; find -L bazel-out/*-dbg*/bin -type f \( -path '*.kmod/*' -o -path '*.koutline/*' -o -name '*.dill' -o -name 'kernel_blob.bin' \) | sort | xargs sha256sum > "$OUT/f$1-$2.sha"); }
log() { bash "$LAB/wipe.sh" "$WS/f$1"; (cd "$WS/f$1"; last 2 $BZ build -c dbg --execution_log_json_file="$RUNNER_TEMP/x$1.json" //app:app); python3 "$LAB/spawns.py" "$RUNNER_TEMP/x$1.json" "$1, $2" | tee -a "$GITHUB_STEP_SUMMARY"; }
rounds() { local s; for s in A B; do log $s "modules and outlines built again"; sums $s rebuilt; (cd "$WS/f$s" && $BZ shutdown); done
  python3 "$LAB/same.py" "Flutter app modules, outlines and kernels" "$OUT/fA-rebuilt.sha" "$OUT/fB-rebuilt.sha"
  python3 "$LAB/rr.py" "modules and outlines built again, Flutter app of 300 libraries, -c dbg" 7 1 "A=BZ=$BZ bash $LAB/wipe.sh $WS/fA;;;cd $WS/fA && $BZ build -c dbg //app:app" "B=BZ=$BZ bash $LAB/wipe.sh $WS/fB;;;cd $WS/fB && $BZ build -c dbg //app:app"
  e() { echo "printf '\nint _b%s() => 1;\n' \$RANDOM\$RANDOM >> $WS/f$1/\$(cd $WS/f$1 && ls -d l*/*/lib/*.dart lib*/*/lib/*.dart 2>/dev/null | head -1)"; }
  python3 "$LAB/rr.py" "private function added at the bottom of the app (control), -c dbg" 10 2 "A=$(e A);;;cd $WS/fA && $BZ build -c dbg //app:app" "B=$(e B);;;cd $WS/fB && $BZ build -c dbg //app:app"
  for s in A B; do (cd "$WS/f$s" && $BZ shutdown); done; }
tests() { local bad=0; cd "$HEAD/rules_flutter"; last 15 $BZ test --keep_going --test_output=errors -- //flutter/tests:unused_inputs_test //flutter/tests:flavor_test //flutter/tests:registrant_twin_test //flutter/tests:kernel_target_modular_test //flutter/tests:scc_module_test || bad=1; $BZ shutdown; return $bad; }
smoke gen
section rounds rounds
section tests tests
finish
