#!/usr/bin/env bash
# Job 2, a second runner: the same build at the same paths from job 1's disk cache (only the machine differs); then path mapping.
export LAB="$HEAD/.optlab" SMOKE_LIMIT=300 SECTION_LIMIT=1300
. "$LAB/lib.sh"; . "$LAB/sections.sh"; export BZ
export DC="$RUNNER_TEMP/dc" X="--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze" GEN="--layers 5 --files 3 --tests 10 --bin --fakes 2"
bt() { local n=$1 d=$2 rc=0; shift 2
  (cd "$d" && $BZ test --keep_going --noshow_progress --test_output=errors --execution_log_json_file="$OUT/$n.json" "$@" //... > "$OUT/$n.log" 2>&1) || rc=$?
  say "- $n: exit $rc, $(grep -hE 'INFO: [0-9]+ process' "$OUT/$n.log" | tail -1)"; [ $rc = 0 ] || grep -E "^ERROR|FAILED|NO STATUS" "$OUT/$n.log" | head -20
  (cd "$d" && $BZ shutdown) || true; }
unpack() { zstd -d -q -c "$GITHUB_WORKSPACE/carry/dc.tar.zst" | tar -C "$RUNNER_TEMP" -xf -; zstd -d -q -c "$GITHUB_WORKSPACE/carry/logs.tar.zst" | tar -C "$OUT" -xf -
  du -sh "$DC"; ls "$OUT"; python3 -m py_compile "$LAB/keys.py" "$LAB/pm.py"; }
r2() { ws c1 "$BASE" $GEN
  bt r2-ws "$WS/c1" --disk_cache="$DC" $X
  bt r2-hooks "$BASE/rules_dart/e2e/build_hooks" --disk_cache="$DC"
  bt r2-web "$BASE/rules_dart/e2e/web_app" --disk_cache="$DC" $X
  for n in ws hooks web; do python3 "$LAB/keys.py" "second runner, same paths, $n" "$OUT/c1-$n.json" "$OUT/r2-$n.json"; done; }
pm() { ws pm "$BASE" --layers 3 --files 3 --tests 6 --bin; python3 "$LAB/pm.py" "$WS/pm" "$BZ" $X; }
smoke unpack
section r2 r2
section pm pm
finish
