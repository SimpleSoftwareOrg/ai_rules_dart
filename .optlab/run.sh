#!/usr/bin/env bash
# Audit run 4: do the gains of #783 (analyzer worker resolves links once) and #817 (DartAnalyze lists unused summaries)
# add up on the flow both claim: `bazel build //...` with the lint aspect after a public function is added to / removed
# from a leaf library. 200 libraries of 3 files, 20 tests, 2 binaries (L1's generator of #817).
# Trees: A = main, B = main + #783, C = main + #817, D = main + #783 + #817 (patches in .optlab/p, applied with git apply).
# Every workspace has its own output base and server; no disk cache; one repository cache for downloads.
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc # setup-bazel names one output base, which several workspaces would share
export T="$RUNNER_TEMP" L="$HEAD/.optlab" S="$GITHUB_STEP_SUMMARY" OUT="$GITHUB_WORKSPACE/optlab-out" RC="$RUNNER_TEMP/rc" WS="$RUNNER_TEMP/ws"
mkdir -p "$OUT" "$RC" "$WS"
printf 'common --repository_cache=%s\ncommon --noshow_progress\ncommon --color=no\nbuild --disk_cache=\n' "$RC" >> ~/.bazelrc
export SMOKE_LIMIT=300 SECTION_LIMIT=1500
. "$L/sections.sh"
say() { echo "$*" | tee -a "$S"; }
MAIN=$(git -C "$BASE" rev-parse HEAD); export MAIN
cat > "$T/bzl" <<'W'
#!/usr/bin/env bash
d=$PWD; while [ ! -e "$d/MODULE.bazel" ]; do d=$(dirname "$d"); done
exec bazel --output_user_root="$RUNNER_TEMP/bz" --output_base="$RUNNER_TEMP/ob/$(basename "$d")" "$@"
W
chmod +x "$T/bzl"; BZ="$T/bzl"; export BZ
X="--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=dart_analyze"; export X

tree() { # NAME PATCH...: $T/t-NAME = main + the patches
  local n=$1 d="$T/t-$1" p; shift
  [ -d "$d" ] || { git -C "$HEAD" worktree add -q --detach "$d" "$MAIN"; for p in "$@"; do git -C "$d" apply "$L/p/$p.patch"; done; }
  say "- tree $n: main $(git -C "$d" rev-parse --short=9 HEAD) + ${*:-nothing}: $(git -C "$d" diff --shortstat)"
}
trees() { tree A; tree B 783; tree C 817; tree D 783 817; }
lint() { (cd "$WS/$1" && $BZ build $X //... > "$OUT/lint-$1.log" 2>&1) || { tail -100 "$OUT/lint-$1.log"; return 1; }; { grep -h " process" "$OUT/lint-$1.log" || true; } | tail -1; }

check() { # every tree applies; the generator runs; the helpers are there
  trees; python3 "$L/gen.py" "$WS/smoke" "$T/t-D/rules_dart" --layers 2 --files 2 --tests 2 --bin; ls "$WS/smoke" > /dev/null
  python3 "$L/flip.py" "$WS/smoke"; python3 "$L/flip.py" "$WS/smoke"; python3 "$AB" --name smoke_ab --pairs 2 --warmup 0 --a true --b true > /dev/null
}
first() { # each tree's workspace, first lint (untimed: builds the analyzer tools of that tree), then one flip, spawns counted
  local n; trees
  for n in A B C D; do
    python3 "$L/gen.py" "$WS/$n" "$T/t-$n/rules_dart" --layers 10 --files 3 --tests 20 --bin
    local t0=$SECONDS r; r=$(lint "$n"); say "- $n first lint: $((SECONDS - t0)) s; $r"
    python3 "$L/flip.py" "$WS/$n"; r=$(lint "$n"); say "- $n after one flip: $r"; python3 "$L/flip.py" "$WS/$n"; r=$(lint "$n")
    (cd "$WS/$n" && $BZ shutdown)
  done
}
pair() { # NAME X Y PAIRS
  (cd "$WS/$2" && $BZ shutdown); (cd "$WS/$3" && $BZ shutdown)
  python3 "$AB" --name "$1" --pairs "$4" --warmup 2 --prep-a "python3 $L/flip.py $WS/$2" --prep-b "python3 $L/flip.py $WS/$3" \
    --a "cd $WS/$2 && $BZ build $X //..." --b "cd $WS/$3 && $BZ build $X //..."
  (cd "$WS/$2" && $BZ shutdown); (cd "$WS/$3" && $BZ shutdown)
}
bd() { pair "817 on top of 783, lint after a public function flips in a leaf, 200 libraries, A=783 B=783+817" B D 10; }
cd_() { pair "783 on top of 817, same flow, A=817 B=783+817" C D 10; }
ac() { pair "817 on main, same flow, A=main B=817" A C 10; }
ab_() { pair "783 on main, same flow, A=main B=783" A B 10; }

smoke check
section first first
section bd bd first
section cd cd_ first
section ac ac first
section ab ab_ first
finish
