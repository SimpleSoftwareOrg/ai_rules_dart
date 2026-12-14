#!/usr/bin/env bash
# Pub code without a user: the old facts scheme, the Starlark twin of the scanner's policy, two leftovers in rules_flutter.
set -euo pipefail
. "$GITHUB_WORKSPACE/head/.optlab/lib.sh"
for v in a:"$BASE" b:"$HEAD"; do n=${v%%:*}
  mk_dart "$SCR/d$n" "${v#*:}" "${v#*:}/rules_dart/e2e/build_runner/pubspec.lock"
  mk_flutter "$SCR/f$n" "${v#*:}" "${v#*:}/rules_flutter/e2e/android_plugins/pubspec.lock"
  for w in d f; do (cd "$SCR/$w$n" && bazel query 'labels(actual, @h0//:all)' --output=build >"$SCR/$w$n.txt" 2>"$SCR/$w$n.err") || { bad "$w$n: the hub does not load"; tail -100 "$SCR/$w$n.err"; }
    O=$(ob "$SCR/$w$n"); mkdir -p "$SCR/gen/$w$n"
    (cd "$O/external" && find . -maxdepth 4 \( -name 'BUILD*' -o -name '*.bzl' \) -path '*h0*' | sort | while read -r f; do echo "== $f"; cat "$f"; done) >"$SCR/gen/$w$n/all.txt"
    sed -i "s#$SCR/$w$n#WS#g; s#${v#*:}#REPO#g; s#$O#OB#g" "$SCR/gen/$w$n/all.txt"
    python3 - "$SCR/$w$n/MODULE.bazel.lock" >"$SCR/gen/$w$n/facts.json" <<'P'
import json,sys
print(json.dumps(json.load(open(sys.argv[1])).get('facts',{}),sort_keys=True,indent=1))
P
  done
done
for w in d f; do for x in all.txt facts.json; do
  [ "$(wc -c <"$SCR/gen/${w}a/$x")" -gt 1000 ] || bad "$w $x is nearly empty"
  same "$SCR/gen/${w}a/$x" "$SCR/gen/${w}b/$x" "$w $x, $(wc -lc <"$SCR/gen/${w}b/$x" | xargs) (lines, bytes)"; done; done
for w in da db fa fb; do (cd "$SCR/$w" && bazel shutdown); done
tests_ab dart_pub rules_dart '//dart/... + //docs/...' 'pub|docs'
tests_ab flutter_pub rules_flutter //flutter/tests/... 'pub|scc'
for w in pub_lock_scc pub_symlink; do [ -f "$HEAD/rules_dart/e2e/$w/e2e.yaml" ] || { bad "no e2e/$w"; continue; }
  (cd "$HEAD/rules_dart/tools" && full "e2e_$w" bazel run --lockfile_mode=off //e2e_runner:e2e_runner -- --workspace="../e2e/$w" --bazel=bazel) && say "e2e/$w: green" || bad "e2e/$w"; done
