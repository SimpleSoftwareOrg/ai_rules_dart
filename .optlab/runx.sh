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
q() { trees; }
smoke q
for x in ${SECTIONS:-cutoff w200}; do section $x $x; done
finish
