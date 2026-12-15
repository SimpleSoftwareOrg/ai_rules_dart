#!/usr/bin/env bash
# Job 1. Shared caches: one build in two checkouts at different paths (and another PATH, TZ, locale) against one disk cache;
# per Dart mnemonic, hits and the reason of every miss. Then determinism: checkout 1 again after `bazel clean`, no cache.
# Job 2 (run2.sh) builds the same on a second runner from this job's disk cache, then tries path mapping.
export LAB="$HEAD/.optlab" SMOKE_LIMIT=600 SECTION_LIMIT=900
. "$LAB/lib.sh"; . "$LAB/sections.sh"; export BZ
export DC="$RUNNER_TEMP/dc" C2="$RUNNER_TEMP/elsewhere/deeper/checkout-2"
export X="--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze"
export GEN="--layers 5 --files 3 --tests 10 --bin --fakes 2"
# bt NAME DIR [FLAGS...]: `bazel test //...` with an execution log in $OUT/NAME.json; a failing build is reported, not fatal.
bt() { local n=$1 d=$2 rc=0; shift 2
  (cd "$d" && $BZ test --keep_going --noshow_progress --test_output=errors --execution_log_json_file="$OUT/$n.json" "$@" //... > "$OUT/$n.log" 2>&1) || rc=$?
  say "- $n: exit $rc, $(grep -hE 'INFO: [0-9]+ process' "$OUT/$n.log" | tail -1)"; [ $rc = 0 ] || grep -E "^ERROR|FAILED|NO STATUS" "$OUT/$n.log" | head -20
  (cd "$d" && $BZ shutdown) || true; }
tiny() { ws tiny "$BASE" --layers 2 --files 2 --tests 2 --bin
  bt smoke "$WS/tiny" --disk_cache="$RUNNER_TEMP/dc-smoke" $X; python3 "$LAB/keys.py" smoke "$OUT/smoke.json" "$OUT/smoke.json" | tail -12; }
c1() { mkdir -p "$(dirname "$C2")"; cp -a "$BASE" "$C2"; ws c1 "$BASE" $GEN
  bt c1-ws "$WS/c1" --disk_cache="$DC" $X
  bt c1-hooks "$BASE/rules_dart/e2e/build_hooks" --disk_cache="$DC"
  bt c1-web "$BASE/rules_dart/e2e/web_app" --disk_cache="$DC" $X
  du -sh "$DC"; }
c2() { python3 "$LAB/gen.py" "$RUNNER_TEMP/elsewhere/ws-2" "$C2/rules_dart" $GEN; mkdir -p "$RUNNER_TEMP/extra-bin"
  export PATH="$RUNNER_TEMP/extra-bin:$PATH" TZ=Asia/Tokyo LC_ALL=C.UTF-8 LANG=C.UTF-8
  bt c2-ws "$RUNNER_TEMP/elsewhere/ws-2" --disk_cache="$DC" $X
  bt c2-hooks "$C2/rules_dart/e2e/build_hooks" --disk_cache="$DC"
  bt c2-web "$C2/rules_dart/e2e/web_app" --disk_cache="$DC" $X
  for n in ws hooks web; do python3 "$LAB/keys.py" "second checkout, $n" "$OUT/c1-$n.json" "$OUT/c2-$n.json"; done; }
det() { local n d
  for n in ws hooks web; do case $n in ws) d="$WS/c1";; hooks) d="$BASE/rules_dart/e2e/build_hooks";; web) d="$BASE/rules_dart/e2e/web_app";; esac
    (cd "$d" && $BZ clean) > /dev/null 2>&1; if [ $n = hooks ]; then bt c1b-$n "$d"; else bt c1b-$n "$d" $X; fi
    python3 "$LAB/keys.py" "same checkout after bazel clean, no cache, $n" "$OUT/c1-$n.json" "$OUT/c1b-$n.json" --same --all; done; }
pack() { mkdir -p "$GITHUB_WORKSPACE/carry"; tar -C "$RUNNER_TEMP" -cf - dc | zstd -T0 -3 -q -o "$GITHUB_WORKSPACE/carry/dc.tar.zst"
  tar -C "$OUT" -cf - $(cd "$OUT" && ls c1-*.json) | zstd -T0 -3 -q -o "$GITHUB_WORKSPACE/carry/logs.tar.zst"; ls -la "$GITHUB_WORKSPACE/carry"; }
smoke tiny
section c1 c1
section pack pack c1
section c2 c2 c1
section det det c1
finish
