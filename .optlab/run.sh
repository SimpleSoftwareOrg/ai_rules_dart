#!/usr/bin/env bash
# How #747, #760 and #768 overlap when every library changed: each alone, #747 with #768, and everything.
export LAB="$HEAD/.optlab" SMOKE_LIMIT=900 SECTION_LIMIT=900
. "$LAB/lib.sh"; . "$LAB/sections.sh"; export BZ; V="$RUNNER_TEMP/v"; mkdir -p "$V"
rr() { python3 "$LAB/rr.py" "$@"; }
tree() { git -C "$HEAD" worktree add -q --detach "$V/$1" ead7f08ee; local n; for n in "${@:2}"; do git -C "$V/$1" apply "$LAB/p/$n.patch"; done; }
trees() { tree main; tree 747 747; tree 760 760; tree 768 768; tree 747-768 747 768; tree all all; ws smain "$V/main" --layers 2 --files 1 --tests 2 --bin; ws sboth "$V/747-768" --layers 2 --files 1 --tests 2 --bin
  for a in main both; do (cd "$WS/s$a"; last 3 $BZ test //...; python3 "$LAB/touch.py" "$WS/s$a"; last 3 $BZ test //...; $BZ shutdown); done; }
run() { local a c=() n=$1; shift; for a in "$@"; do ws o$a "$V/$a" --layers 15 --tests 40 --bin; (cd "$WS/o$a"; last 2 $BZ build //...); c+=("$a=python3 $LAB/touch.py $WS/o$a;;;cd $WS/o$a && $BZ build //..."); done
  rr "$n" 6 2 "${c[@]}"
  for a in "$@"; do python3 "$LAB/touch.py" "$WS/o$a"; (cd "$WS/o$a"; $BZ build --execution_log_json_file="$RUNNER_TEMP/x.json" //... > /dev/null 2>&1; say "- $a, spawns: $(grep -ho '"mnemonic": "[A-Za-z]*"' "$RUNNER_TEMP/x.json" | sort | uniq -c | awk '{print $3, $1}' | tr -d '"' | paste -sd, -)"; $BZ shutdown); rm -rf "$WS/o$a"; done; }
checks() { run "all 300 libraries edited, 40 tests, 2 binaries" main 747 768 747-768; }
rest() { run "the same, with 760" main 760 all; }
smoke trees
section checks checks
section rest rest
finish
