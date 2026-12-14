#!/usr/bin/env bash
# Pub code without a user: the old facts scheme, the Starlark twin of the scanner's policy, two leftovers in rules_flutter.
set -euo pipefail
. "$GITHUB_WORKSPACE/head/.optlab/lib.sh"
fail=0
for v in a:"$BASE" b:"$HEAD"; do n=${v%%:*}
  mk_dart "$SCR/d$n" "${v#*:}" "${v#*:}/rules_dart/e2e/build_runner/pubspec.lock"
  mk_flutter "$SCR/f$n" "${v#*:}" "${v#*:}/rules_flutter/e2e/android_plugins/pubspec.lock"
  for w in d f; do (cd "$SCR/$w$n" && bazel query 'labels(actual, @h0//:all)' --output=build >"$SCR/$w$n.txt" 2>"$SCR/$w$n.err") || { fail=1; tail -20 "$SCR/$w$n.err"; }
    O=$(ob "$SCR/$w$n"); mkdir -p "$SCR/gen/$w$n"
    (cd "$O/external" && find . -maxdepth 4 \( -name 'BUILD*' -o -name '*.bzl' \) -path '*h0*' | sort | while read -r f; do echo "== $f"; cat "$f"; done) >"$SCR/gen/$w$n/all.txt"
    sed -i "s#$SCR/$w$n#WS#g; s#${v#*:}#REPO#g; s#$O#OB#g" "$SCR/gen/$w$n/all.txt"
    python3 - "$SCR/$w$n/MODULE.bazel.lock" >"$SCR/gen/$w$n/facts.json" <<'P'
import json,sys
print(json.dumps(json.load(open(sys.argv[1])).get('facts',{}),sort_keys=True,indent=1))
P
  done
done
for w in d f; do for x in all.txt facts.json; do cmp "$SCR/gen/${w}a/$x" "$SCR/gen/${w}b/$x" && say "$w $x: identical, $(wc -lc <"$SCR/gen/${w}b/$x" | xargs) (lines, bytes)" || fail=1; done; done
(cd "$HEAD/rules_dart" && bazel test --lockfile_mode=off --keep_going //dart/tests/pub_scc_facts/... //dart/pub/... //docs/... //dart/tests:pub_archive_scan_test //dart/tests:pub_symlink_test $(bazel query --lockfile_mode=off 'filter("pub", tests(//dart/tests/...))' 2>/dev/null) 2>&1 | tail -60) | tee -a "$GITHUB_STEP_SUMMARY" || fail=1
(cd "$HEAD/rules_flutter" && bazel test --lockfile_mode=off --keep_going //flutter/tests/pub_walk/... $(bazel query --lockfile_mode=off 'filter("pub|scc", tests(//flutter/tests/...))' 2>/dev/null) 2>&1 | tail -60) | tee -a "$GITHUB_STEP_SUMMARY" || fail=1
(cd "$HEAD/rules_dart/tools" && for w in pub_lock_scc pub_symlink; do [ -f "../e2e/$w/e2e.yaml" ] || continue; bazel run --lockfile_mode=off //e2e_runner:e2e_runner -- --workspace="../e2e/$w" --bazel=bazel 2>&1 | tail -12 || exit 1; done) | tee -a "$GITHUB_STEP_SUMMARY" || fail=1
exit $fail
