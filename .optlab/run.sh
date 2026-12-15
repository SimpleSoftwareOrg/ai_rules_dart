#!/usr/bin/env bash
# E33 = E27 + generated files named in the layout manifest by their path below the output root, their real paths passed
# by the reading action (`--layout-gen`, path-mapped): a generated library must now lint under mapping and hit across -c.
# E27 path mapping for the analysis actions (#853 follow-up): DartAnalyzerSummary, DartAnalyze, DartFormat and DartFix pass the
# stage and project directories as Files (format_each) instead of `.path` strings, on top of #853's prototype (B = this branch).
# What maps, what a -c opt / -c dbg lint then takes from a fastbuild disk cache, why the rest misses, the test
# configuration's duplicate actions inside one build, a generated library under mapping, outputs equal, covering tests.
export LAB="$HEAD/.optlab" SMOKE_LIMIT=700 SECTION_LIMIT=1100
. "$LAB/lib.sh"; . "$LAB/sections.sh"; export BZ
export X="--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze"
MAP="--config=map"
MAPM='DartKernel|DartKernelBig|DartKernelLink|DartImportCheck|DartAnalyzerSdkSummary|DartAnalyzerSummary|DartAnalyzerSummaryBig|DartAnalyze|DartAnalyzeBig|DartFormat|DartFix|DartCompile'
mapws() { printf '%s\n' 'common:map --experimental_output_paths=strip' "common:map --modify_execution_info=^($MAPM)\$=+supports-path-mapping" >> "$WS/$1/.bazelrc"; }
xf() { if [ -e "$OUT/fmt_ok" ]; then echo "$X --output_groups=+dart_format"; else echo "$X"; fi; }
tiny() { ws tiny "$HEAD" --layers 2 --files 2 --tests 2 --bin; mapws tiny; cd "$WS/tiny"; last 3 $BZ build $X //...
  if $BZ build $X --output_groups=+dart_format //... > "$OUT/fmt.log" 2>&1; then touch "$OUT/fmt_ok"; echo "format check passes: lint = analyze + format"
  else grep -E "ERROR|rror" "$OUT/fmt.log" | head -20 || true; echo "format check fails on the generated workspace: lint = analyze only"; fi
  $BZ build $MAP $(xf) --keep_going //... 2>&1 | grep -E "ERROR|rror:|processes" | head -30 || true; $BZ shutdown; }
gen() { # a library with a generated source beside a source one, and one above it, linted plain, then mapped in fastbuild
  # and -c opt from one disk cache: the -c opt lint must take every analysis action of g and g2 from the cache
  ws gm "$HEAD" --layers 1 --gen; mapws gm; cd "$WS/gm"; last 2 $BZ build $(xf) //g/... //g2/...
  local rc=0; $BZ build $MAP $(xf) --disk_cache="$RUNNER_TEMP/dcg" --keep_going //g/... //g2/... > "$OUT/gen-map.log" 2>&1 || rc=$?
  say "- generated library linted under mapping: exit $rc"; grep -E "ERROR|rror:|No such|processes" "$OUT/gen-map.log" | head -20 || true
  rc=0; $BZ build $MAP $(xf) -c opt --disk_cache="$RUNNER_TEMP/dcg" --execution_log_json_file="$OUT/gen-opt.json" //g/... //g2/... > "$OUT/gen-opt.log" 2>&1 || rc=$?
  say "- then -c opt under mapping from that cache: exit $rc, $(grep -E 'processes' "$OUT/gen-opt.log" | tail -1)"
  python3 - "$OUT/gen-opt.json" <<'Q' | tee -a "$GITHUB_STEP_SUMMARY"
import collections, sys, os
sys.path.insert(0, os.environ["LAB"]); from keys import spawns, norm
c = collections.defaultdict(collections.Counter)
for e in spawns(sys.argv[1]):
    n = norm(e); c[n["m"]]["s"] += 1; c[n["m"]]["hit"] += n["hit"]
print("  - -c opt spawns (hits/all): " + ", ".join(f"{m} {v['hit']}/{v['s']}" for m, v in sorted(c.items())))
Q
  $BZ shutdown; }
pm() { ws pmB "$HEAD" --layers 3 --files 3 --tests 6 --bin; PM_TAG=B- python3 "$LAB/pm.py" "$WS/pmB" "$BZ" $(xf)
  local r; r=$(ls "$OUT"/pm-B-round*.json | sort | tail -1)
  KEYS_NORM=1 python3 "$LAB/keys.py" "why -c opt misses, against the last mapped fastbuild" "$r" "$OUT/pm-B-c-opt.json"
  (cd "$WS/pmB" && $BZ shutdown); }
dup() { # one clean fastbuild lint, fresh disk cache each: the test configuration (dart_test's vm_product transition) repeats actions
  local a; ws du "$HEAD" --layers 3 --files 3 --tests 6 --bin; ws dm "$HEAD" --layers 3 --files 3 --tests 6 --bin; mapws du; mapws dm
  for a in du dm; do (cd "$WS/$a"; s=$(date +%s); $BZ build --disk_cache="$RUNNER_TEMP/dc-$a" --execution_log_json_file="$OUT/dup-$a.json" $([ $a = dm ] && echo $MAP) $(xf) //... > "$OUT/dup-$a.log" 2>&1
    say "- clean fastbuild lint, $a: $(( $(date +%s) - s )) s, $(grep -E 'processes' "$OUT/dup-$a.log" | tail -1)"; $BZ shutdown); done
  python3 - "$OUT/dup-du.json" "$OUT/dup-dm.json" <<'P' | tee -a "$GITHUB_STEP_SUMMARY"
import collections, sys, os
sys.path.insert(0, os.environ["LAB"]); from keys import spawns, norm
print("\n| mnemonic | spawns, none | ran, none | spawns, mapped | ran, mapped |\n|---|---|---|---|---|")
c = {}
for k, f in zip(("u", "m"), sys.argv[1:]):
    c[k] = collections.defaultdict(collections.Counter)
    for e in spawns(f):
        n = norm(e); c[k][n["m"]]["s"] += 1; c[k][n["m"]]["ran"] += not n["hit"]
for m in sorted(set(c["u"]) | set(c["m"]), key=lambda m: -c["u"][m]["s"]):
    if m.startswith("Dart"): print(f"| {m} | {c['u'][m]['s']} | {c['u'][m]['ran']} | {c['m'][m]['s']} | {c['m'][m]['ran']} |")
P
}
eq() { # -c opt lint outputs: built with mapping from a fastbuild disk cache (m) against built without mapping and without cache (u)
  local a; ws u "$HEAD" --layers 3 --files 3 --tests 6 --bin; ws m "$HEAD" --layers 3 --files 3 --tests 6 --bin; mapws u; mapws m
  (cd "$WS/m"; last 1 $BZ build --disk_cache="$RUNNER_TEMP/dcm" $MAP $(xf) --output_groups=+dart_analyzer_summaries //...
    last 1 $BZ build --remote_download_outputs=all --disk_cache="$RUNNER_TEMP/dcm" $MAP $(xf) --output_groups=+dart_analyzer_summaries -c opt //...)
  (cd "$WS/u"; last 1 $BZ build $(xf) --output_groups=+dart_analyzer_summaries -c opt //...)
  for a in u m; do (cd "$WS/$a"; find -L bazel-out/*opt*/bin -type f \( -name '*.sum' -o -name '*.summary.digest' -o -name '*.analyzed' -o -name '*.formatted' -o -path '*.kmod/*' -o -name '*.dill' -o -name '*.import_check' \) | sed -E 's|^bazel-out/[^/]*-ST-[0-9a-f]+/|bazel-out/ST/|' | sort > "$OUT/opt-$a.list"
    find -L bazel-out/*opt*/bin -type f \( -name '*.sum' -o -name '*.summary.digest' -o -name '*.analyzed' -o -name '*.formatted' -o -path '*.kmod/*' -o -name '*.dill' -o -name '*.import_check' \) | sort | xargs -r sha256sum | sed -E 's|  bazel-out/[^/]*-ST-[0-9a-f]+/|  bazel-out/ST/|' > "$OUT/opt-$a.sha"
    echo "$a: $(wc -l < "$OUT/opt-$a.sha") files, $(grep -c '\.sum$' "$OUT/opt-$a.sha") summaries"; $BZ shutdown); done
  python3 "$LAB/same.py" "-c opt summaries, digests, analyze/format stamps, modules, kernels: mapped from a fastbuild cache against plain" "$OUT/opt-u.sha" "$OUT/opt-m.sha"; }
tests() { cd "$HEAD/rules_dart"; local rc=0 t
  t=$($BZ query 'attr(name, "analy|summar|format|fix|layout|lint", tests(//dart/tests/...)) except attr(tags, "manual", //dart/tests/...)' 2>/dev/null | tr '\n' ' ')
  t="$t //dart/private/tools:project_layout_test //dart/private/tools:analyze_runner_test //dart/private/tools:analysis_session_test //dart/private/tools:analyzer_summary_test //dart/private/tools:analyzer_summary_excludes_test //dart/private/tools:fix_runner_test //dart/private/tools:format_runner_test"
  echo "$(echo $t | wc -w) tests"; $BZ test --keep_going --test_output=errors -- $t > "$OUT/tests.log" 2>&1 || rc=$?
  grep -E "^//.*(FAILED|NO STATUS)|Executed|ERROR" "$OUT/tests.log" | head -40 || true; [ $rc = 0 ] || tail -n 120 "$OUT/tests.log"; $BZ shutdown; return $rc; }
smoke tiny
section gen gen
# pm passed in run 49493847032 (same hits as E27); this rerun checks format and analysis of the changed tools
section tests tests
finish
