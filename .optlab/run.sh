#!/usr/bin/env bash
# Bundled module kernels for every module of 2+ components: main against main with the worker startup flag
# --bundle-min-kernels=2 (no code change; flag arm = `build --worker_extra_flag=DartKernel(Big)=--bundle-min-kernels=2`),
# plus a second copy of main as a control. 200 libraries x 3 files (3 SCCs each), //bin:kernel. Same rules_dart tree in
# all arms; each workspace has its own output base. Linux or Windows (runs-on decides).
case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*) WIN=1 ;; *) WIN=0 ;; esac
if [ "$WIN" = 1 ]; then
  export GITHUB_WORKSPACE="${GITHUB_WORKSPACE//\\//}" RUNNER_TEMP="${RUNNER_TEMP//\\//}" MSYS2_ARG_CONV_EXCL="*" MSYS_NO_PATHCONV=1 HEAD="${HEAD//\\//}"
  py=python; W=C:/q; OB=C:/b; RC="$(cygpath -u "$USERPROFILE")/.bazelrc"; python3() { python "$@"; }; export -f python3; export AB_BASH="$(cygpath -w "$(command -v bash)")"
else py=python3; W="$RUNNER_TEMP/ws"; OB="$RUNNER_TEMP/ob"; RC="$HOME/.bazelrc"; fi
[ -f "$RC" ] && { grep -v output_base "$RC" > "$RC.n" || true; mv "$RC.n" "$RC"; }
export LAB="$HEAD/.optlab" OUT="$GITHUB_WORKSPACE/optlab-out" SMOKE_LIMIT=900 SECTION_LIMIT=1100 WIN py W OB BZ=bazel
mkdir -p "$W" "$OB" "$OUT"; . "$LAB/sections.sh"
say() { echo "$*" | tee -a "$GITHUB_STEP_SUMMARY"; }
FLAG='build --worker_extra_flag=DartKernel=--bundle-min-kernels=2
build --worker_extra_flag=DartKernelBig=--bundle-min-kernels=2'
# gws NAME ARM GEN-ARGS...: workspace from the one rules_dart tree; the flag arm gets the two lines above
gws() { local n=$1 a=$2; shift 2; $py "$LAB/gen.py" "$W/$n" "$HEAD/rules_dart" "$@"
  printf 'startup --output_base=%s\ncommon --noshow_progress\ncommon --repository_cache=%s\n' "$OB/$n" "$OB/rc" >> "$W/$n/.bazelrc"
  [ "$a" = flag ] && echo "$FLAG" >> "$W/$n/.bazelrc"; return 0; }
op() { (cd "$W/$1" && $BZ info output_path 2>/dev/null | tr -d '\r'); }
ARMS="main ctl flag"
# correctness: 3 layers x 20 libraries x 3 files, 6 tests, binaries; build + test; modules, linked kernels, test results
small() { local a; for a in main flag; do gws c$a $a --layers 3 --files 3 --tests "${N_TESTS:-6}" --bin
    (cd "$W/c$a"; last 4 $BZ test //... ; cat bazel-testlogs/l*/*/t*_test/test.log 2>/dev/null | sed -E 's/[0-9]+:[0-9]+ //; s/\(?[0-9.]+ ?m?s\)?//g' | sort > "$OUT/tests-$a.txt" || true
     say "- $a: $($BZ test //... 2>&1 | grep -E 'Executed|passed' | tail -1)"); done
  $py "$LAB/kcheck.py" "$(op cmain)" "$(op cflag)" | tee -a "$GITHUB_STEP_SUMMARY"
  if cmp -s "$OUT/tests-main.txt" "$OUT/tests-flag.txt"; then say "- test logs (timestamps dropped) equal: $(wc -l < "$OUT/tests-main.txt") lines"; else say "- test logs differ"; diff "$OUT/tests-main.txt" "$OUT/tests-flag.txt" | head -20; fi
  for a in main flag; do (cd "$W/c$a"; $BZ shutdown); done; }
setup() { local a; for a in $ARMS; do gws r$a $a --layers 10 --files 3 --bin; (cd "$W/r$a"; last 2 $BZ build //bin:kernel); done; }
files() { local a; for a in main flag; do (cd "$W/r$a"; bash "$LAB/wipe.sh" "$W/r$a"; $BZ build --execution_log_json_file="$OUT/files-$a.json" //bin:kernel > "$OUT/files-$a.log" 2>&1
    $py "$LAB/outs.py" "$OUT/files-$a.json" "$a" | tee -a "$GITHUB_STEP_SUMMARY"; $py "$LAB/wlog.py" "$OUT/files-$a.json" "$a, all modules rebuilt" > "$OUT/wlog-$a.md"
    grep -E "^\| DartKernel " "$OUT/wlog-$a.md" | tee -a "$GITHUB_STEP_SUMMARY" || true); done; }
rr() { $py "$LAB/rr.py" "$@"; }
rebuild() { local a c=(); for a in $ARMS; do op r$a > "$OUT/op-$a"; c+=("$a=$py $LAB/wipe.py $(cat "$OUT/op-$a");;;cd $W/r$a && $BZ build //bin:kernel"); done
  rr "$(uname -s): every module and outline rebuilt (wipe), 200 libraries x 3 files, //bin:kernel" "${N_RE:-12}" 1 "${c[@]}"; }
body() { local a c=(); for a in $ARMS; do c+=("$a=$py $LAB/body.py $W/r$a;;;cd $W/r$a && $BZ build //bin:kernel"); done
  rr "$(uname -s): body edit of the bottom library (l0/p0_0 src/f1.dart), //bin:kernel" "${N_BODY:-15}" 1 "${c[@]}"; }
api() { local a c=(); for a in $ARMS; do c+=("$a=$py $LAB/api.py $W/r$a;;;cd $W/r$a && $BZ build //bin:kernel"); done
  rr "$(uname -s): leaf API edit (public function renamed in l0/p0_0 x.dart), //bin:kernel" "${N_API:-12}" 1 "${c[@]}"; }
same() { local a; for a in main flag; do $py "$LAB/body.py" "$W/r$a" 424242; $py "$LAB/api.py" "$W/r$a" 4242; (cd "$W/r$a"; last 1 $BZ build //bin:kernel); done
  $py "$LAB/kcheck.py" "$(op rmain)" "$(op rflag)" | tee -a "$GITHUB_STEP_SUMMARY"; }
phases() { local a; for a in main flag; do (cd "$W/r$a"; for i in 1 2; do bash "$LAB/wipe.sh" "$W/r$a"; $BZ build --worker_extra_flag=DartKernel=--worker-timing //bin:kernel > "$OUT/ph-$a-$i.log" 2>&1; done
    mkdir -p "$OUT/wl-$a"; cp "$(dirname "$(dirname "$(dirname "$(op r$a)")")")"/bazel-workers/*DartKernel*.log "$OUT/wl-$a/" 2>/dev/null || cp "$($BZ info output_base 2>/dev/null | tr -d '\r')"/bazel-workers/*DartKernel*.log "$OUT/wl-$a/"
    $py "$LAB/wtime.py" "$(uname -s), $a, DartKernel worker phases (2 rebuilds; first has new workers)" "$OUT/wl-$a"/*.log | tee -a "$GITHUB_STEP_SUMMARY"); done; }
cleanup() { local a; for a in $ARMS; do (cd "$W/r$a"; $BZ shutdown); done; }
[ "$WIN" = 1 ] && export N_RE=8 N_BODY=10 N_API=10 N_TESTS=2
# B3: the rebuild flow only (B2's ran past its limit: one bash chmod/rm per directory in wipe.sh); one-process wipe.py
smoke setup
section rebuild rebuild
cleanup
finish
