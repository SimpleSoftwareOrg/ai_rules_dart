#!/usr/bin/env bash
# Task 1: the 300 test entry modules that still recompile after a new define value, on H47's 301-package workspace (every
# test has `defines = ["API=..."]`, mid59 reads API: 14 libraries have it in their closure), plus a chain of 20 pure-Dart
# packages with a dart_test each (d15 reads API: 5 of 20). All arms have #786's prototype with workspace env_keys.
#   A: tests without env_keys (#786 + its workspace comment, as filed)
#   B: tests state env_keys too (this branch: the entry compiles with only those of its defines)
#   C: tests without env_keys, rules with lane 1's #787 + #807 (defines in the closure file, unread -> unused input)
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc # setup-bazel names one output base, which three workspaces would share
export T="$RUNNER_TEMP" L="$HEAD/.optlab" S="$GITHUB_STEP_SUMMARY" SMOKE_LIMIT=600 SECTION_LIMIT=900
. "$L/sections.sh"
say() { tee -a "$S"; }
value() { # GLOB [VALUE]: another value of API in every test of the BUILD files GLOB names
  local n="${2:-$RANDOM$RANDOM}"; sed -i "s/defines = \[\"API=[^\"]*\"\]/defines = [\"API=$n\"]/" $1
}
export -f value
rc() { printf 'common --repository_cache=%s/repo\nbuild --disk_cache=%s/dc\n' "$T" "$T" > "$1/.bazelrc.user"; }
check() {
  python3 -m py_compile "$L/scale.py" "$L/count.py" "$L/multi.py"
  python3 "$L/multi.py" smoke_multi 1 "x||true" "y||true" > /dev/null
  python3 "$L/scale.py" "$T/ws_a" "$HEAD" --define API=1 --reader mid59 --env-keys --dart 20 | say
  python3 "$L/scale.py" "$T/ws_b" "$HEAD" --define API=1 --reader mid59 --env-keys --test-env-keys --dart 20
  rc "$T/ws_a"; rc "$T/ws_b"
  local v; for v in a b; do cd "$T/ws_$v"; last 1 bazel build --nobuild //packages/... //dart/...; done
}
c_ready() { # C's rules: this tree plus lane 1's patch (#787 + #807, rules only)
  mkdir -p "$T/rules_c"; cp -a "$HEAD/rules_dart" "$HEAD/rules_flutter" "$T/rules_c/"
  (cd "$T/rules_c" && git apply --verbose "$L/l1.patch" 2>&1 | tail -3)
  python3 "$L/scale.py" "$T/ws_c" "$T/rules_c" --define API=1 --reader mid59 --env-keys --dart 20 > /dev/null
  rc "$T/ws_c"; cd "$T/ws_c"; last 1 bazel build --nobuild //packages/... //dart/...
}
arms() { echo a b; [ -e "$T/c.ok" ] && echo c || true; }
first() {
  local v; for v in $(arms); do
    cd "$T/ws_$v"; local s=$SECONDS
    last 3 bazel test //packages/... //dart/... --test_output=errors
    echo "$v: first build and test of 320 tests $((SECONDS - s)) s (shared disk cache: B takes A's); $(grep -ho 'tests="[0-9]*" failures="[0-9]*"' bazel-testlogs/packages/*/*/test.xml | sort | uniq -c | tr '\n' ' '); dart: $(ls bazel-testlogs/dart/*/t_test/test.log | wc -l) logs" | say
  done
}
spawns() { # a new value of API in the 300 Flutter tests: what runs
  local v; for v in $(arms); do
    cd "$T/ws_$v"; value "packages/*/BUILD.bazel"
    last 3 bazel test //packages/... --execution_log_json_file="$T/x_$v.json"; python3 "$L/count.py" "$v: new API value, 300 flutter_test" "$T/x_$v.json" | say
  done
}
dart() { # the same for the 20 dart_test
  local v; for v in $(arms); do
    cd "$T/ws_$v"; value "dart/*/BUILD.bazel"
    last 3 bazel test //dart/... --execution_log_json_file="$T/d_$v.json"; python3 "$L/count.py" "$v: new API value, 20 dart_test" "$T/d_$v.json" | say
  done
}
timing() {
  local specs=() v
  for v in $(arms); do specs+=("$v|value '$T/ws_$v/packages/*/BUILD.bazel'|cd $T/ws_$v && bazel test //packages/..."); done
  python3 "$L/multi.py" all_300_tests_after_a_new_value 5 "${specs[@]}"
}
cmpall() { # X Y: every test kernel of workspace X against Y's
  local n=0 d=0 f
  while read -r f; do n=$((n + 1)); cmp -s "$f" "${f/ws_$1/ws_$2}" || d=$((d + 1)); done < <(find -L "$T/ws_$1/bazel-bin/packages" "$T/ws_$1/bazel-bin/dart" -maxdepth 3 -name '*.dill' | sort)
  echo "$n test kernels of $1, $d differ in $2"
}
same() { # one value in every arm, all kernels compared pairwise; the first differences shown
  local x v
  for x in 7 12345; do
    for v in $(arms); do value "$T/ws_$v/packages/*/BUILD.bazel" "$x"; value "$T/ws_$v/dart/*/BUILD.bazel" "$x"; (cd "$T/ws_$v" && last 1 bazel test //packages/... //dart/...); done
    echo "API=$x: A-B $(cmpall a b); A-C $(cmpall a c); B-C $(cmpall b c)" | say
    [ "$x" = 7 ] || continue
    for v in b c; do
      python3 "$L/bdiff.py" "$T/ws_a/bazel-bin/packages/pkg0/a_test.dill" "$T/ws_$v/bazel-bin/packages/pkg0/a_test.dill" | head -20
      python3 "$L/bdiff.py" "$T/ws_a/bazel-bin/packages/leaf0/t0_test.dill" "$T/ws_$v/bazel-bin/packages/leaf0/t0_test.dill" | head -20
      python3 "$L/bdiff.py" "$T/ws_a/bazel-bin/packages/leaf0/t0_test.flutter_entry.kmod" "$T/ws_$v/bazel-bin/packages/leaf0/t0_test.flutter_entry.kmod" | head -20
    done
    find -L "$T/ws_a/bazel-bin/dart" -maxdepth 3 -name '*.dill' | head -3
    ls -la "$T/ws_a/bazel-bin/packages/leaf0/" | head -30
  done
}
smoke check
section c_ready c_ready
case "$SECTIONS_PASSED" in *" c_ready "*) touch "$T/c.ok" ;; esac
section first first
section same same first
for v in a b c; do (cd "$T/ws_$v" 2> /dev/null && bazel shutdown) || true; done
finish
