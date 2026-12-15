#!/usr/bin/env bash
# The e2e workspaces as a user meets them, one after another on this fresh runner, each with its own empty repository cache and output
# base: (1) cold: the first Linux command of its e2e.yaml that builds or tests (downloads, analysis, build); (2) warm: the same in a new
# output base with the repository cache (and its contents cache) that (1) filled, as a second checkout sees it; (3) two body edits of a
# Dart source the command builds (lib/ first), each followed by the command. Every run has a JSON profile (eprof.py: actions by owner,
# critical path, repositories). Downloads = the repository cache's content_addressable after (1); disk = the output base after (1).
# No rules change: main only ($BASE).
set -euo pipefail
. "$GITHUB_WORKSPACE/head/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
MODE=$(cat "$HEAD/.optlab/mode")
E="$HEAD/.optlab/eprof.py"; ED="$HEAD/.optlab/edit.py"; T0=$SECONDS
BUDGET=${BUDGET:-900} # no new workspace after this many seconds of run.sh (with SECTION_LIMIT 900: at most 30 min)
TABLE="$OUT/table.tsv"
printf 'workspace\tcommand\tcold_exit\tcold_s\twarm_exit\twarm_s\tedit1_s\tedit2_s\tdownload_MB\tdownload_files\tcontents_MB\toutput_base_MB\texternal_MB\tactions_cold\taction_s_cold\trules_actions_cold\trules_action_s_cold\tcp_cold_s\trepos\trepo_s\tactions_warm\tcp_warm_s\tactions_edit\tcp_edit_s\tedit_file\n' >"$TABLE"

ms() { du -sm "$1" 2>/dev/null | cut -f1 || echo 0; }
now() { date +%s.%N; }
# bz LABEL: runs "$CMD" in $W with the output base $OB, the repository cache $RCW and a profile; leaves seconds and exit in $S_ and $X_
bz() {
  local lab="$1" verb rest t1 t2
  verb=$(echo "$CMD" | awk '{print $2}'); rest="${CMD#bazel "$verb"}"
  t1=$(now); X_=0
  (cd "$W" && eval "bazel --output_base=\"$OB\" $verb --repository_cache=\"$RCW\" --profile=\"$P/$lab.json.gz\" $PFLAGS --noshow_progress $rest") >"$P/$lab.log" 2>&1 || X_=$?
  t2=$(now); S_=$(python3 -c "print(round($t2 - $t1, 2))")
  python3 "$E" "$P/$lab.json.gz" detail >"$P/$lab.prof.json" 2>"$P/$lab.prof.txt" || echo '{}' >"$P/$lab.prof.json"
  echo "  $lab: exit $X_, $S_ s; $(grep -E '^INFO: [0-9]+ process' "$P/$lab.log" | tail -1); $(grep -E 'Executed [0-9]+ out of' "$P/$lab.log" | tail -1)"
  [ "$X_" = 0 ] || { echo "  --- $lab failed, its last 40 lines:"; tail -40 "$P/$lab.log"; }
}
j() { python3 -c "import json,sys; d=json.load(open('$1')); v=eval(sys.argv[1]); print(v)" "$2" 2>/dev/null || echo -; }
down() { (cd "$W" && bazel --output_base="$OB" shutdown) >/dev/null 2>&1 || true; }
wipe() { chmod -R u+w "$1" 2>/dev/null || true; rm -rf "$1"; }

survey_one() { # WORKSPACE COMMAND
  WS="$1"; CMD="$2"; W="$BASE/$WS"; n=$(echo "$WS" | tr '/' '_'); P="$OUT/$n"; mkdir -p "$P"
  OB="$SCR/ob-$n"; RCW="$SCR/rc-$n"; wipe "$OB"; wipe "$RCW"
  say "== $WS: $CMD (free disk $(df -m "$SCR" | awk 'NR==2{print $4}') MB)"
  bz cold; CX=$X_; CS=$S_
  DL=$(ms "$RCW/content_addressable"); DLF=$(find "$RCW/content_addressable" -type f 2>/dev/null | wc -l | tr -d ' ' || true)
  CC=$(ms "$RCW/contents"); OBM=$(ms "$OB"); EXM=$(ms "$OB/external")
  echo "  disk: output base $OBM MB (external $EXM, execroot $(ms "$OB/execroot") MB), downloads $DL MB in $DLF files, contents cache $CC MB"
  du -sm "$OB/external"/* 2>/dev/null | sort -rn | head -8 | sed 's/^/    ext /' || true
  find "$RCW/content_addressable" -type f -size +5M -exec ls -l {} + 2>/dev/null | awk '{print $5}' | sort -rn | head -8 | tr '\n' ' ' | sed 's/^/    largest downloads (bytes): /' || true; echo
  # what the downloads are (the checkout's tables name each sha256) and what the contents cache holds per repository
  local f h
  for f in $(find "$RCW/content_addressable" -name file -size +3M 2>/dev/null); do
    h=$(basename "$(dirname "$f")")
    echo "    dl $(($(stat -c %s "$f") / 1000000)) MB $h $(cd "$BASE" && git grep -h -m1 -B2 "$h" -- '*.bzl' '*.json' '*.lock' 2>/dev/null | tr -s ' \n' ' ' | cut -c1-160 || true)"
  done
  for f in "$OB"/external/*; do [ -L "$f" ] && echo "$(du -smL "$f" 2>/dev/null | cut -f1) $(basename "$f")"; done | sort -rn | head -10 | sed 's/^/    contents /' || true
  down; wipe "$OB"
  bz warm; WX=$X_; WSS=$S_
  # the edit: a Dart source the command builds
  local pats tpf; pats=$(echo "$CMD" | tr ' ' '\n' | grep -E '^(//|@)' | tr '\n' ' ' || true)
  tpf=$(echo "$CMD" | tr ' ' '\n' | sed -n 's/^--target_pattern_file=//p')
  [ -z "$tpf" ] || pats=$(grep -E '^(//|@)' "$W/$tpf" | tr '\n' ' ' || true)
  (cd "$W" && bazel --output_base="$OB" query --noshow_progress "kind('source file', deps(set($pats)))" --output=label) >"$P/sources.txt" 2>"$P/sources.err" || true
  EF=$(python3 "$ED" pick "$W" "$P/sources.txt" || true); E1=-; E2=-
  if [ -n "$EF" ] && [ "$WX" = 0 ]; then
    python3 "$ED" apply "$W/$EF" "optlab edit 1" >/dev/null; bz edit1; E1=$S_; [ "$X_" = 0 ] || E1="x$X_:$S_"
    git -C "$BASE" checkout -- "$WS/$EF"; python3 "$ED" apply "$W/$EF" "optlab edit 2" >/dev/null; bz edit2; E2=$S_; [ "$X_" = 0 ] || E2="x$X_:$S_"
    git -C "$BASE" checkout -- "$WS/$EF"
  else echo "  no edit: file '$EF', warm exit $WX"; fi
  down
  local c="$P/cold.prof.json" w="$P/warm.prof.json" e="$P/edit2.prof.json"
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$WS" "$CMD" "$CX" "$CS" "$WX" "$WSS" "$E1" "$E2" \
    "$DL" "$DLF" "$CC" "$OBM" "$EXM" "$(j "$c" "d['actions']")" "$(j "$c" "d['action_s']")" "$(j "$c" "d['by_owner'].get('rules',[0,0])[0]")" \
    "$(j "$c" "d['by_owner'].get('rules',[0,0])[1]")" "$(j "$c" "d['cp_s']")" "$(j "$c" "d['repos']")" "$(j "$c" "d['repo_s']")" \
    "$(j "$w" "d['actions']")" "$(j "$w" "d['cp_s']")" "$(j "$e" "d['actions']")" "$(j "$e" "d['cp_s']")" "${EF:--}" >>"$TABLE"
  for l in cold warm edit2; do [ -f "$P/$l.prof.json" ] && echo "  $l: $(cut -c1-900 "$P/$l.prof.json")"; done
  say "  -> cold $CS s (exit $CX), warm $WSS s (exit $WX), edits $E1 / $E2 s, downloads $DL MB, output base $OBM MB, edit file ${EF:--}"
  wipe "$OB"; wipe "$RCW"
}

smoke_() {
  python3 -m py_compile "$E" "$ED" "$AB"; bash -n "$HEAD/.optlab/run.sh"
  say "$(uname -sr); $(nproc) CPUs; $(free -g | awk '/Mem/{print $2" GB"}'); free disk $(df -m "$SCR" | awk 'NR==2{print $4}') MB; mode $MODE; Bazel $(cd "$BASE/rules_dart/e2e/smoke" && bazel --output_base="$SCR/ob-probe" version 2>/dev/null | head -1)"
  (cd "$BASE/rules_dart/e2e/smoke" && bazel --output_base="$SCR/ob-probe" help build 2>/dev/null | grep -o -E -- '--\[no\]experimental_profile_include_target_label|--\[no\]profile_include_target_label' | head -1) >"$SCR/pflag" || true
  echo "profile label flag: $(cat "$SCR/pflag")"
  (cd "$BASE/rules_dart/e2e/smoke" && bazel --output_base="$SCR/ob-probe" shutdown) || true; wipe "$SCR/ob-probe"
}
SMOKE_LIMIT=200 smoke smoke_
PFLAGS=""; f=$(sed 's/\[no\]//' "$SCR/pflag"); [ -z "$f" ] || PFLAGS="$f"
export -f survey_one bz j down wipe ms now say; export PFLAGS E ED OUT SCR TABLE BASE HEAD GITHUB_STEP_SUMMARY
export SECTION_LIMIT=900
while IFS=$'\t' read -r b ws cmd; do
  case "$b" in "#"*|"") continue ;; esac
  [ "$b" = "$MODE" ] || continue
  if [ $((SECONDS - T0)) -ge "$BUDGET" ]; then say "SKIPPED (time budget): $ws"; continue; fi
  eval "s_$(echo "$ws" | tr '/' '_')() { survey_one '$ws' '$cmd'; }"
  section "$(echo "$ws" | tr '/' '_')" "s_$(echo "$ws" | tr '/' '_')"
done <"$HEAD/.optlab/ws.tsv"
say ""; say "### table"; column -t -s $'\t' "$TABLE" | cut -c1-400 | tee -a "$GITHUB_STEP_SUMMARY"
finish
