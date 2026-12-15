#!/usr/bin/env bash
# Item 1 of the seventh L1 agent on macOS or Windows (one job): the sandboxed `cp -RL` outline copy (p/rl.patch, on main)
# against main: builds and tests (and on macOS with --spawn_strategy=sandboxed), body-edit cut-off with action-cache
# checks after the edit, published entries (files, not symlinks), outputs byte-identical. 3 x 20 and 15 x 20 libraries.
case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*) WIN=1 ;; *) WIN=0 ;; esac
if [ "$WIN" = 1 ]; then
  export GITHUB_WORKSPACE="${GITHUB_WORKSPACE//\\//}" RUNNER_TEMP="${RUNNER_TEMP//\\//}" MSYS2_ARG_CONV_EXCL="*" MSYS_NO_PATHCONV=1 HEAD="${HEAD//\\//}"
  py=python; W=C:/q; V=C:/v; OB=C:/b; RC="$(cygpath -u "$USERPROFILE")/.bazelrc"; python3() { python "$@"; }; export -f python3; export AB_BASH="$(cygpath -w "$(command -v bash)")"
else py=python3; W="$RUNNER_TEMP/ws"; V="$RUNNER_TEMP/v"; OB="$RUNNER_TEMP/ob"; RC="$HOME/.bazelrc"; fi
# setup-bazel's single output base in the home rc (read after the workspace's) would make every workspace share one server
[ -f "$RC" ] && { grep -v output_base "$RC" > "$RC.n" || true; mv "$RC.n" "$RC"; }
export LAB="$HEAD/.optlab" OUT="$GITHUB_WORKSPACE/optlab-out" SMOKE_LIMIT=1500 SECTION_LIMIT=1500 WIN py W V OB BZ=bazel
mkdir -p "$W" "$V" "$OB" "$OUT"; . "$LAB/sections.sh"; . "$LAB/xplat.sh"
gws() { $py "$LAB/gen.py" "$W/$1" "$V/$2/rules_dart" "${@:3}"; printf 'startup --output_base=%s\ncommon --noshow_progress\ncommon --repository_cache=%s\n' "$OB/$1" "$OB/rc" >> "$W/$1/.bazelrc"; }
w200() { local i; trees; gws w main --layers 10 --files 3 --bin; cd "$W/w"; last 2 $BZ build //bin:kernel
  for i in 1 2 3; do bash "$LAB/wipe.sh" "$W/w" -v; s=$SECONDS; $BZ build --execution_log_json_file="$OUT/w200-$i.json" //bin:kernel > "$OUT/w200-$i.log" 2>&1
    say "- $(uname -s) 200 libraries, modules and outlines rebuilt, round $i: $((SECONDS - s)) s; $(grep processes "$OUT/w200-$i.log" | tail -1)"; done
  $py "$LAB/wlog.py" "$OUT/w200-3.json" "$(uname -s), 200 libraries, round 3" | tee -a "$GITHUB_STEP_SUMMARY"
  # the workers' own phases: a timing flag starts new workers (other key), so one warm-up round with it, then the measured one
  for i in 4 5; do bash "$LAB/wipe.sh" "$W/w" -v
    s=$SECONDS; $BZ build --worker_extra_flag=DartKernel=--worker-timing --execution_log_json_file="$OUT/w200-$i.json" //bin:kernel > "$OUT/w200-$i.log" 2>&1
    say "- round $i (worker timing on): $((SECONDS - s)) s; $(grep processes "$OUT/w200-$i.log" | tail -1)"; done
  cp "$($BZ info output_base 2>/dev/null | tr -d '\r')"/bazel-workers/*DartKernel*.log "$OUT/" 2>/dev/null || true
  $py "$LAB/wtime.py" "$(uname -s), DartKernel worker phases, rounds 4 (new workers) and 5" "$OUT"/*DartKernel*.log | tee -a "$GITHUB_STEP_SUMMARY"
  $py "$LAB/wlog.py" "$OUT/w200-5.json" "$(uname -s), 200 libraries, round 5 (timing on)" | tee -a "$GITHUB_STEP_SUMMARY"; $BZ shutdown; }
# item 3 lead: a module writes 18 + sources library-digest files (16 name shards at least); p/sh4.patch = #763 (one shard below 16 sources)
shards() { local a i c=(); trees; [ -d "$V/sh4" ] || { git -C "$HEAD" worktree add -q --detach "$V/sh4" HEAD; git -C "$V/sh4" apply "$LAB/p/sh4.patch"; }
  for a in main sh4; do gws s$a $a --layers 10 --files 3 --bin; (cd "$W/s$a"; last 1 $BZ build //bin:kernel)
    c+=("$a=bash $LAB/wipe.sh $W/s$a;;;cd $W/s$a && $BZ build //bin:kernel"); done
  [ "${NORR:-0}" = 1 ] || $py "$LAB/rr.py" "$(uname -s): every module and outline rebuilt, 200 libraries x 3 files, //bin:kernel" 8 1 "${c[@]}"
  for a in main sh4; do (cd "$W/s$a"; for i in 1 2; do bash "$LAB/wipe.sh" "$W/s$a"; $BZ build --worker_extra_flag=DartKernel=--worker-timing --execution_log_json_file="$OUT/s$a-$i.json" //bin:kernel > "$OUT/s$a-$i.log" 2>&1; done
    mkdir -p "$OUT/wl-$a"; cp "$($BZ info output_base 2>/dev/null | tr -d '\r')"/bazel-workers/*DartKernel*.log "$OUT/wl-$a/" 2>/dev/null || true
    $py "$LAB/wtime.py" "$(uname -s), $a, DartKernel worker phases (2 rounds)" "$OUT/wl-$a"/*.log | tee -a "$GITHUB_STEP_SUMMARY"
    $py "$LAB/wlog.py" "$OUT/s$a-2.json" "$(uname -s), $a, second timing round" | tee -a "$GITHUB_STEP_SUMMARY"
    say "- $a outputs per DartKernel: $($py -c "import json,sys,collections; t=open(sys.argv[1],encoding='utf-8').read(); d=json.JSONDecoder(); i=0; c=collections.Counter()
while t[i:].strip():
    while t[i].isspace(): i+=1
    e,i=d.raw_decode(t,i)
    if e.get('mnemonic')=='DartKernel': c[len(e.get('actualOutputs') or [])]+=1
print(dict(c))" "$OUT/s$a-2.json")"; $BZ shutdown); done; }
# #906's cost on this host: every module and outline rebuilt, main (local copy) against fix (sandboxed cp -RL)
rebuild() { local a c=(); trees
  for a in main fix; do gws r$a $a --layers 15 --files 3 --bin; (cd "$W/r$a"; last 1 $BZ build //bin:kernel)
    c+=("$a=bash $LAB/wipe.sh $W/r$a;;;cd $W/r$a && $BZ build //bin:kernel"); done
  $py "$LAB/rr.py" "$(uname -s): every module and outline rebuilt, 300 libraries x 3 files, //bin:kernel" 8 1 "${c[@]}"
  for a in main fix; do (cd "$W/r$a"; bash "$LAB/wipe.sh" "$W/r$a"; $BZ build --execution_log_json_file="$OUT/r$a.json" //bin:kernel > "$OUT/r$a.log" 2>&1
    say "- $a: $(grep processes "$OUT/r$a.log" | tail -1)"; $py "$LAB/wlog.py" "$OUT/r$a.json" "$(uname -s), $a, one more rebuild" | grep -v "metric keys" | tee -a "$GITHUB_STEP_SUMMARY"; $BZ shutdown); done; }
q() { trees; }
smoke q
for x in ${SECTIONS:-cutoff w200}; do section $x $x; done
finish
