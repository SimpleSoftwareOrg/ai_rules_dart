#!/usr/bin/env bash
# #776 steps 1 and 2, the pure deletions: rules_flutter's copy of the commit message check goes (its callers use rules_dart/tools'
# //changelog:check, as release does), and rules_dart/tools/vm, which nothing names, goes. Proof: nothing depends on either (query on A),
# both workspaces still analyse in full (B), the tools' tests green on both sides, the remaining checker gives the same verdicts as the
# deleted one over the last 300 commits, and the rewritten commit-msg hook accepts a good message and refuses a bad one.
set -euo pipefail
. "$GITHUB_WORKSPACE/head/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
REV=$(git -C "$BASE" rev-parse HEAD)
smoke_() { bash -n "$HEAD/.optlab/run.sh"; python3 -m py_compile "$AB"; say "$(uname -sr); $(nproc) CPUs; base $REV"; git -C "$HEAD" diff --stat "$REV" HEAD -- . ':!.optlab' ':!.github/workflows/optlab.yaml' | tail -12; }
refs() {
  local o
  o=$(cd "$BASE/rules_dart/tools" && bazel query --lockfile_mode=off 'rdeps(//..., //vm/...) except //vm/...' 2>"$OUT/q1.err") || { tail -30 "$OUT/q1.err"; bad "query vm"; }
  say "A, rules_dart/tools: targets outside //vm that depend on //vm/...: [${o}]"; [ -z "$o" ] || bad "something depends on //vm"
  o=$(cd "$BASE/rules_flutter" && bazel query --lockfile_mode=off 'rdeps(//..., //tools/changelog:check) except //tools/changelog:check' 2>"$OUT/q2.err") || { tail -30 "$OUT/q2.err"; bad "query check"; }
  say "A, rules_flutter: targets that depend on //tools/changelog:check: [${o}]"; [ -z "$o" ] || bad "something depends on the check"
  (cd "$BASE/rules_dart/tools" && bazel shutdown); (cd "$BASE/rules_flutter" && bazel shutdown)
}
analyse() { # B analyses whole; A too, for the comparison
  local v R
  for v in a b; do [ $v = a ] && R="$BASE" || R="$HEAD"
    (cd "$R/rules_dart/tools" && last 3 bazel build --lockfile_mode=off --nobuild //...) || bad "rules_dart/tools //... does not analyse on $v"
    (cd "$R/rules_flutter" && last 3 bazel build --lockfile_mode=off --nobuild //tools/... //lint/... //:all) || bad "rules_flutter tools do not analyse on $v"
    (cd "$R/rules_dart/tools" && bazel shutdown); (cd "$R/rules_flutter" && bazel shutdown)
  done
}
tests_tools() { tests_ab rdtools rules_dart/tools '//...' '.'; }
tests_flutter() { tests_ab rftools rules_flutter '//tools/...' '.'; }
verdicts() { # the deleted checker (A) and the kept one (B) over the same commits
  local r="$REV~300..$REV" ra=0 rb=0
  (cd "$BASE/rules_flutter" && bazel run --lockfile_mode=off --ui_event_filters=-info --noshow_progress --show_result=0 //tools/changelog:check -- --range "$r") >"$OUT/verdict-a.txt" 2>&1 || ra=$?; echo "exit $ra" >>"$OUT/verdict-a.txt"
  (cd "$HEAD/rules_dart/tools" && bazel run --lockfile_mode=off --ui_event_filters=-info --noshow_progress --show_result=0 //changelog:check -- --range "$r") >"$OUT/verdict-b.txt" 2>&1 || rb=$?; echo "exit $rb" >>"$OUT/verdict-b.txt"
  tail -5 "$OUT/verdict-a.txt"; tail -5 "$OUT/verdict-b.txt"
  say "verdicts over $r: A $(grep -c . "$OUT/verdict-a.txt") lines, B $(grep -c . "$OUT/verdict-b.txt") lines"
  same "$OUT/verdict-a.txt" "$OUT/verdict-b.txt" "commit verdicts of the deleted and the kept checker"
}
hook() { # the new commit-msg entry of rules_flutter's pre-commit config, run as prek runs it
  local entry; entry=$(python3 - "$HEAD/rules_flutter/.pre-commit-config.yaml" <<'PY'
import re, sys
t = open(sys.argv[1]).read(); m = re.search(r"id: commit-message.*?entry: (bash -c '.*?' _)\n", t, re.S); print(m.group(1))
PY
)
  echo "entry: $entry"
  printf 'fix(flutter): a fix\n\nChangelog: skip\n' >"$SCR/good.msg"; printf 'not a conventional subject\n' >"$SCR/bad.msg"
  local g=0 b=0; (cd "$HEAD/rules_flutter" && eval "$entry $(python3 -c "import os;print(os.path.relpath('$SCR/good.msg'))")") >"$OUT/hook-good.txt" 2>&1 || g=$?
  (cd "$HEAD/rules_flutter" && eval "$entry $SCR/bad.msg") >"$OUT/hook-bad.txt" 2>&1 || b=$?
  tail -5 "$OUT/hook-good.txt"; tail -5 "$OUT/hook-bad.txt"
  say "hook: good message (relative path) exit $g, bad message exit $b"; [ $g = 0 ] && [ $b != 0 ] || bad "hook verdicts"
}
SMOKE_LIMIT=60 smoke smoke_; export SECTION_LIMIT=900
section refs refs
section analyse analyse
section tests_tools tests_tools
section tests_flutter tests_flutter
section verdicts verdicts
section hook hook
finish
