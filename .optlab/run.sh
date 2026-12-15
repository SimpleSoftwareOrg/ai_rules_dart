#!/usr/bin/env bash
# E25: the closure of an analysis (summaries, package records, the layout's package records) in files the request names unused (B),
# against #787 + #817 without it (A, commit 303d58008). Flow: lint after a leaf gains or loses a package in its BUILD file.
export LAB="$HEAD/.optlab" SMOKE_LIMIT=780 SECTION_LIMIT=900
. "$LAB/lib.sh"; . "$LAB/sections.sh"; export BZ
export X="--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze" RA="$RUNNER_TEMP/armA"
git -C "$HEAD" worktree add --detach "$RA" 303d58008 > /dev/null 2>&1 || true
v() { [ "$1" = A ] && echo "$RA" || echo "$HEAD"; }
n() { python3 - "$1" "$2" <<'P' | tee -a "$GITHUB_STEP_SUMMARY"
import collections, json, sys
t = open(sys.argv[1]).read(); d = json.JSONDecoder(); i = 0; c = collections.Counter()
while t[i:].strip():
    while t[i].isspace(): i += 1
    e, i = d.raw_decode(t, i); c[e.get("mnemonic")] += 1
print(f"- {sys.argv[2]}: " + (", ".join(f"{m} {n}" for m, n in c.most_common()) or "no spawn"))
P
}
count() { local w=$1 m=$2 i; shift 2; for i in gains loses; do python3 "$LAB/toggle.py" "$WS/$w"; (cd "$WS/$w"; last 3 $BZ build --execution_log_json_file="$RUNNER_TEMP/x.json" $X "$@"); n "$RUNNER_TEMP/x.json" "$m, the leaf $i a package"; done; }
# The tiny workspaces are the big ones' directories, so the big ones find the tools in their output base.
tiny() { local s; for s in A B; do ws $s "$(v $s)" --layers 2 --files 3 --tests 2 --bin; (cd "$WS/$s"; last 3 $BZ build $X //...); count $s "tiny $s" //...; (cd "$WS/$s"; $BZ shutdown); done; }
build() { local s; for s in A B; do rm -rf "$WS/$s"/l* "$WS/$s"/bin; ws $s "$(v $s)" --layers 10 --files 3 --tests 20 --bin; (cd "$WS/$s"; last 3 $BZ build $X //...); count $s "200 libraries, 20 tests, 2 binaries, lint, $s" //...; done; }
pairs() { local s; for s in A B; do (cd "$WS/$s" && $BZ shutdown); done
  python3 "$LAB/rr.py" "lint after a leaf gains or loses a package, 200 libraries" 12 2 "A=python3 $LAB/toggle.py $WS/A;;;cd $WS/A && $BZ build $X //..." "B=python3 $LAB/toggle.py $WS/B;;;cd $WS/B && $BZ build $X //..."
  python3 "$LAB/rr.py" "lint after a public function is added to or removed from a leaf (control)" 8 2 "A=python3 $LAB/flip.py $WS/A;;;cd $WS/A && $BZ build $X //..." "B=python3 $LAB/flip.py $WS/B;;;cd $WS/B && $BZ build $X //..."
  python3 "$LAB/rr.py" "analysis of 200 libraries with lint" 10 2 "A=cd $WS/A && $BZ build --nobuild $X --define=n=\$RANDOM //..." "B=cd $WS/B && $BZ build --nobuild $X --define=n=\$RANDOM //..."
  for s in A B; do say "- heap after gc, $s: $(heap $s)"; done
  for s in A B; do (cd "$WS/$s"; find -L bazel-out/*/bin -type f \( -name '*.sum' -o -name '*.summary.digest' -o -name '*.analyzed' \) | sort | xargs sha256sum > "$OUT/$s.sha"); done
  python3 "$LAB/same.py" "summaries, digests and stamps after the edits" "$OUT/A.sha" "$OUT/B.sha"; for s in A B; do (cd "$WS/$s" && $BZ shutdown); done; }
EDITS="new dependency in BUILD,the same one layer up,new public"; export EDITS
edits() { python3 "$LAB/edits.py" A "$WS/A" "$BZ" --lint --only "$EDITS"; python3 "$LAB/edits.py" B "$WS/B" "$BZ" --lint --only "$EDITS"; for s in A B; do (cd "$WS/$s" && $BZ shutdown); done; }
breaks() { # dependency changes that must change what the lint says, in both arms, with the same findings
  local s; for s in A B; do ( cd "$WS/$s"; u=l1/p1_0/lib/x.dart; ub=l1/p1_0/BUILD.bazel; cp $u $RUNNER_TEMP/u; cp $ub $RUNNER_TEMP/ub
    grep -q extra/ex0 l0/p0_0/BUILD.bazel || python3 "$LAB/toggle.py" "$WS/$s"
    # ex2: a package outside every closure (ex1 is not: l0/p0_0 -> ex0 -> ex1)
    mkdir -p extra/ex2/lib; echo 'int ex2(int x) => x + 3;' > extra/ex2/lib/x.dart
    printf '%s\n' 'load("@rules_dart//dart:defs.bzl", "dart_library")' 'dart_library(name = "ex2", srcs = glob(["lib/**/*.dart"]), package_name = "ex2", language_version = "3.11", visibility = ["//visibility:public"])' > extra/ex2/BUILD.bazel
    $BZ build $X //... > /dev/null 2>&1 || true
    # 1. an import of a package that is in no dependency of l1/p1_0: fails; 2. the dependency added: passes
    sed -i "1i import 'package:ex2/x.dart' as nex;" $u; echo 'int viaEx2(int x) => nex.ex2(x);' >> $u
    if $BZ build --keep_going $X //l1/... > "$OUT/break1-$s.log" 2>&1; then echo "$s: break 1 was not seen"; exit 1; fi
    sed -i 's|deps = \[|deps = ["//extra/ex2", |' $ub; last 2 $BZ build $X //...
    # 3. a dependency the source imports taken out of BUILD: fails again; 4. restored
    cp $RUNNER_TEMP/u $u; d=$(grep -o '"//l0/p0_[0-9]*"' $RUNNER_TEMP/ub | head -1); cp $RUNNER_TEMP/ub $ub; sed -i "s|$d, ||; s|, $d||; s|$d||" $ub
    if $BZ build --keep_going $X //l1/p1_0/... > "$OUT/break3-$s.log" 2>&1; then echo "$s: break 3 ($d) was not seen"; cat $ub; exit 1; fi
    cp $RUNNER_TEMP/ub $ub; last 2 $BZ build $X //...
    grep -hoE "^ +(error|warning|info) - .*|ERROR: .*(rror|uri).*" "$OUT/break1-$s.log" "$OUT/break3-$s.log" | sed "s|$WS/$s||g" | sort > "$OUT/found-$s.txt" ); wc -l "$OUT/found-$s.txt"; done
  diff "$OUT/found-A.txt" "$OUT/found-B.txt"; [ -s "$OUT/found-A.txt" ]; head -20 "$OUT/found-B.txt"; }
tests() { cd "$HEAD/rules_dart"; local rc=0 t d
  $BZ build //dart/private/tools:analysis_cache_test >/dev/null 2>&1 || true; d=$(find -L "$($BZ info output_base 2>/dev/null)/external" -maxdepth 4 -type f -name dart -path '*/bin/dart' 2>/dev/null | head -1); say "- formatter: $d"
  "$d" format dart/private/tools/analyzer_summary.dart dart/private/tools/project_layout.dart || true; git diff -- dart/private/tools > "$OUT/format.diff"; cat "$OUT/format.diff"; say "- lines the formatter changed: $(grep -c '^[-+][^-+]' "$OUT/format.diff")"; git checkout -- dart/private/tools
  t=$($BZ query 'kind(test, //dart/private/tools:all)' 2>/dev/null | grep -iE "analy|layout|summary|worker|lint|format|fix"; $BZ query 'kind(test, //dart/tests:all)' 2>/dev/null | grep -iE "analy|lint|summary|format|layout" | grep -v dart_analysis_test_direct)
  $BZ test --keep_going --test_output=errors -- $t > "$OUT/tests.log" 2>&1 || rc=$?; grep -E "PASSED|FAILED|NO STATUS|Executed|ERROR" "$OUT/tests.log" || true; [ $rc = 0 ] || tail -n 250 "$OUT/tests.log"; $BZ shutdown; return $rc; }
smoke tiny
section build build
section pairs pairs build
section edits edits build
section breaks breaks build
section tests tests
finish
