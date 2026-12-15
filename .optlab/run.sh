#!/usr/bin/env bash
# E26 path mapping (--experimental_output_paths=strip) with a prototype that passes Files, not `.path` strings, to the Dart
# actions' command lines (B = this branch). What still breaks, what a -c switch then takes from a disk cache, what the
# sandboxed workers path mapping needs cost, and that without the flag nothing changes against main (A).
export LAB="$HEAD/.optlab" SMOKE_LIMIT=700 SECTION_LIMIT=1100
. "$LAB/lib.sh"; . "$LAB/sections.sh"; export BZ
export X="--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze"
v() { [ "$1" = A ] && echo "$BASE" || echo "$HEAD"; }
MAP="--config=map"
# mapws WS: the path-mapping flags as --config=map in the workspace's .bazelrc
mapws() { printf '%s\n' 'common:map --experimental_output_paths=strip' 'common:map --modify_execution_info=^(DartKernel|DartKernelBig|DartKernelLink|DartImportCheck|DartAnalyzerSdkSummary|DartAnalyzerSummary|DartAnalyze|DartCompile)$=+supports-path-mapping' >> "$WS/$1/.bazelrc"; }
tiny() { ws tiny "$HEAD" --layers 2 --files 2 --tests 2 --bin; mapws tiny; cd "$WS/tiny"; last 3 $BZ build //...; $BZ build $MAP //... 2>&1 | grep -E "ERROR|rror:|processes" | head -30 || true; $BZ shutdown; }
pm() { ws pm$1 "$(v $1)" --layers 3 --files 3 --tests 6 --bin; PM_TAG=$1- python3 "$LAB/pm.py" "$WS/pm$1" "$BZ" $X; (cd "$WS/pm$1" && $BZ shutdown); }
same() { local s; for s in A B; do ws s$s "$(v $s)" --layers 5 --files 3 --tests 10 --bin; (cd "$WS/s$s"; last 2 $BZ build //...
    find -L bazel-out/*/bin -type f \( -path '*.kmod/*' -o -path '*.koutline/*' -o -path '*.klib/*' -o -name '*.dill' -o -name '*.import_check' \) | sort | xargs sha256sum > "$OUT/s$s.sha"; $BZ shutdown); done
  python3 "$LAB/same.py" "without the flag, main against the prototype" "$OUT/sA.sha" "$OUT/sB.sha"; }
cost() { # prototype only, 60 libraries: per round a clean fastbuild build (logged), then the first -c opt build (timed), one disk cache per arm emptied each round
  local a; ws u "$HEAD" --layers 3 --files 3 --tests 6 --bin; ws m "$HEAD" --layers 3 --files 3 --tests 6 --bin; mapws u; mapws m
  for a in u m; do (cd "$WS/$a"; last 1 $BZ build $([ $a = m ] && echo $MAP) //...); done
  p() { echo "cd $WS/$1 && $BZ clean && rm -rf $RUNNER_TEMP/dc$1 && s=\$(date +%s.%N) && $BZ build --disk_cache=$RUNNER_TEMP/dc$1 $2 //... && python3 -c \"import time; print(time.time() - \$s)\" >> $OUT/clean-$1.txt"; }
  python3 "$LAB/rr.py" "first -c opt build after a clean fastbuild build with a disk cache, 60 libraries, 6 tests, 2 binaries: path mapping (sandboxed workers) against none" 5 0 \
    "none=$(p u '');;;cd $WS/u && $BZ build --disk_cache=$RUNNER_TEMP/dcu -c opt //..." "mapped=$(p m "$MAP");;;cd $WS/m && $BZ build --disk_cache=$RUNNER_TEMP/dcm $MAP -c opt //..."
  python3 - "$OUT/clean-u.txt" "$OUT/clean-m.txt" <<'P' | tee -a "$GITHUB_STEP_SUMMARY"
import statistics, sys
u, m = ([float(x) for x in open(f).read().split()] for f in sys.argv[1:])
n = min(len(u), len(m)); d = [b - a for a, b in zip(u[:n], m[:n])]
print(f"- clean fastbuild build (the untimed part of each round): none {statistics.median(u):.1f} s, mapped {statistics.median(m):.1f} s, median of deltas {statistics.median(d):+.1f} s, mapped slower in {sum(x > 0 for x in d)}/{n}")
P
  for a in u m; do (cd "$WS/$a"; $BZ build --disk_cache=$RUNNER_TEMP/dc$a $([ $a = m ] && echo $MAP) -c opt --execution_log_json_file=$RUNNER_TEMP/o$a.json //... 2>&1 | grep -E "processes" | sed "s/^/- -c opt again, $a: /" | tee -a "$GITHUB_STEP_SUMMARY")
    find -L "$WS/$a"/bazel-out/k8-opt/bin -type f \( -path '*.kmod/*' -o -name '*.dill' -o -name '*.import_check' \) 2>/dev/null | sed "s|$WS/$a/||" | sort | (cd "$WS/$a" && xargs -r sha256sum) > "$OUT/opt-$a.sha"; (cd "$WS/$a"; $BZ shutdown); done
  python3 "$LAB/same.py" "-c opt modules, kernels and stamps, mapped against none" "$OUT/opt-u.sha" "$OUT/opt-m.sha"; }
edits() { # item 4 on main: the rows E14 left open (doc comment was an artefact of a disk cache switched off)
  ws e "$BASE" --layers 5 --files 3 --tests 10 --bin; python3 "$LAB/edits.py" main "$WS/e" "$BZ" --lint --only "doc comment,comment at the end,value of a const,new file nobody imports,file nobody imports removed,pubspec.lock"; (cd "$WS/e" && $BZ shutdown); }
tests() { cd "$HEAD/rules_dart"; local rc=0; $BZ test --keep_going --test_output=errors -- //dart/tests:all > "$OUT/tests.log" 2>&1 || rc=$?
  grep -E "^//.*(FAILED|NO STATUS)|Executed|ERROR" "$OUT/tests.log" | head -40; [ $rc = 0 ] || tail -n 120 "$OUT/tests.log"; $BZ shutdown; return $rc; }
eq() { # -c opt outputs: built with mapping from a fastbuild disk cache (m) against built without mapping and without cache (u)
  local a; ws u "$HEAD" --layers 3 --files 3 --tests 6 --bin; ws m "$HEAD" --layers 3 --files 3 --tests 6 --bin; mapws u; mapws m
  (cd "$WS/m"; last 1 $BZ build --disk_cache=$RUNNER_TEMP/dcm $MAP //...; last 1 $BZ build --remote_download_outputs=all --disk_cache=$RUNNER_TEMP/dcm $MAP -c opt //...; last 3 $BZ test --remote_download_outputs=all --disk_cache=$RUNNER_TEMP/dcm $MAP -c opt //...)
  (cd "$WS/u"; last 1 $BZ build -c opt //...)
  for a in u m; do (cd "$WS/$a"; find -L bazel-out/k8-opt/bin -type f \( -path '*.kmod/*' -o -path '*.koutline/*' -o -name '*.dill' -o -name '*.import_check' -o -name 'exe' \) | sort | xargs -r sha256sum > "$OUT/opt-$a.sha"; wc -l < "$OUT/opt-$a.sha"; $BZ shutdown); done
  python3 "$LAB/same.py" "-c opt modules, outlines, kernels, stamps and the AOT exe: mapped from a fastbuild cache against plain" "$OUT/opt-u.sha" "$OUT/opt-m.sha"; }
smoke tiny
section eq eq
# pm: run 49480165150; cost: run 49483547288; same (no flag): 8,994 equal and tests 479/479 in run 49471291770
finish
