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
mapws() { printf '%s\n' 'common:map --experimental_output_paths=strip' 'common:map --modify_execution_info=^(DartKernel|DartKernelBig|DartKernelLink|DartImportCheck)$=+supports-path-mapping' >> "$WS/$1/.bazelrc"; }
tiny() { ws tiny "$HEAD" --layers 2 --files 2 --tests 2 --bin; mapws tiny; cd "$WS/tiny"; last 3 $BZ build //...; $BZ build $MAP //... 2>&1 | grep -E "ERROR|rror:|processes" | head -30 || true; $BZ shutdown; }
pm() { ws pm$1 "$(v $1)" --layers 3 --files 3 --tests 6 --bin; PM_TAG=$1- python3 "$LAB/pm.py" "$WS/pm$1" "$BZ" $X; (cd "$WS/pm$1" && $BZ shutdown); }
same() { local s; for s in A B; do ws s$s "$(v $s)" --layers 5 --files 3 --tests 10 --bin; (cd "$WS/s$s"; last 2 $BZ build //...
    find -L bazel-out/*/bin -type f \( -path '*.kmod/*' -o -path '*.koutline/*' -o -path '*.klib/*' -o -name '*.dill' -o -name '*.import_check' \) | sort | xargs sha256sum > "$OUT/s$s.sha"; $BZ shutdown); done
  python3 "$LAB/same.py" "without the flag, main against the prototype" "$OUT/sA.sha" "$OUT/sB.sha"; }
cost() { # B only: clean fastbuild build with and without mapping (sandboxed workers), then the -c opt switch from a disk cache
  ws m "$HEAD" --layers 5 --files 3 --tests 10 --bin; ws u "$HEAD" --layers 5 --files 3 --tests 10 --bin; mapws m; mapws u; (cd "$WS/m"; last 1 $BZ build $MAP //...); (cd "$WS/u"; last 1 $BZ build //...)
  python3 "$LAB/rr.py" "clean build of 100 libraries, 10 tests, 2 binaries: path mapping (sandboxed workers) against none" 4 1 "none=cd $WS/u && $BZ clean;;;cd $WS/u && $BZ build //..." "mapped=cd $WS/m && $BZ clean;;;cd $WS/m && $BZ build $MAP //..."
  python3 "$LAB/rr.py" "-c opt after fastbuild, disk cache filled by the fastbuild build" 4 0 \
    "none=cd $WS/u && $BZ clean && rm -rf $RUNNER_TEMP/dcu && $BZ build --disk_cache=$RUNNER_TEMP/dcu //...;;;cd $WS/u && $BZ build --disk_cache=$RUNNER_TEMP/dcu -c opt //..." \
    "mapped=cd $WS/m && $BZ clean && rm -rf $RUNNER_TEMP/dcm && $BZ build --disk_cache=$RUNNER_TEMP/dcm $MAP //...;;;cd $WS/m && $BZ build --disk_cache=$RUNNER_TEMP/dcm $MAP -c opt //..."
  for s in m u; do (cd "$WS/$s"; $BZ build --disk_cache=$RUNNER_TEMP/dc$s $([ $s = m ] && echo $MAP) -c dbg //... 2>&1 | grep -E "processes" | sed "s/^/- -c dbg, $s: /" | tee -a "$GITHUB_STEP_SUMMARY"; $BZ shutdown); done; }
edits() { # item 4 on main: the rows E14 left open (doc comment was an artefact of a disk cache switched off)
  ws e "$BASE" --layers 5 --files 3 --tests 10 --bin; python3 "$LAB/edits.py" main "$WS/e" "$BZ" --lint --only "doc comment,comment at the end,value of a const,new file nobody imports,file nobody imports removed,pubspec.lock"; (cd "$WS/e" && $BZ shutdown); }
tests() { cd "$HEAD/rules_dart"; local rc=0; $BZ test --keep_going --test_output=errors -- //dart/tests:all > "$OUT/tests.log" 2>&1 || rc=$?
  grep -E "^//.*(FAILED|NO STATUS)|Executed|ERROR" "$OUT/tests.log" | head -40; [ $rc = 0 ] || tail -n 120 "$OUT/tests.log"; $BZ shutdown; return $rc; }
smoke tiny
pmA() { pm A; }; pmB() { pm B; }
section pm-main pmA
section pm-prototype pmB
# same: 8,994 outputs equal without the flag (run 49471291770); cost: next run
# tests: 479/479 in run 49471291770 with these rules
finish
