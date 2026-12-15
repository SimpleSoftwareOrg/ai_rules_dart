#!/usr/bin/env bash
# Task 3: remote/disk caching of Flutter actions. e2e/stock_dev_loop (Linux desktop, web, three widget tests, an image, fonts,
# a shader, l10n, a plugin) in two checkouts at different paths, each with its own output base, against ONE disk cache: the
# spawns of the second that are not cache hits, and why (inputs, arguments, environment), and whether their outputs are the
# same anyway. Then each flow again in the first checkout after `bazel clean`, without the cache: outputs that differ for equal
# inputs (non-determinism). Task 5: what each clean flow leaves in bazel-out against what its product holds. Main's rules.
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc
export T="$RUNNER_TEMP" L="$HEAD/.optlab" S="$GITHUB_STEP_SUMMARY" SECTION_LIMIT=900 SMOKE_LIMIT=400
. "$L/sections.sh"
say() { tee -a "$S"; }
W1="$T/a/ws"; W2="$T/second_checkout/somewhere/else/ws"; DC="$T/dc"
FLOWS="dbg opt web"
fargs() { case "$1" in dbg) echo "-c dbg //:app_linux" ;; opt) echo "-c opt //:app_linux" ;; web) echo "//:web" ;; esac; }
TESTS="//:widget_test //:project_files_test //packages/counter_lib:counter_lib_test"
check() {
  for f in loop_ws det sizes; do python3 -m py_compile "$L/$f.py"; done
  python3 "$L/loop_ws.py" "$W1" "$BASE"; python3 "$L/loop_ws.py" "$W2" "$BASE"
  cd "$W1"; last 2 bazel build --nobuild -c dbg //:app_linux //:web
  cd "$W2"; last 2 bazel build --nobuild -c dbg //:app_linux //:web
}
both() { # every flow and the tests, first in W1, then in W2, one disk cache
  local w n name
  for w in 1 2; do
    n="W$w"; cd "${!n}"; local s=$SECONDS
    for name in $FLOWS; do
      last 2 bazel build $(fargs $name) --disk_cache="$DC" --execution_log_json_file="$T/x${w}_$name.json"
    done
    last 2 bazel test $TESTS --disk_cache="$DC" --execution_log_json_file="$T/x${w}_tests.json"
    echo "checkout $w: all flows and tests $((SECONDS - s)) s" | say
  done
}
keys() {
  local name args
  for name in $FLOWS; do python3 "$L/det.py" keys "second checkout, $name ($(fargs $name))" "$T/x1_$name.json" "$T/x2_$name.json" | say; done
  python3 "$L/det.py" keys "second checkout, tests" "$T/x1_tests.json" "$T/x2_tests.json" | say
}
again() { # each flow alone after `bazel clean`, without the cache: non-determinism, and its bazel-out against its product
  cd "$W1"; local name args out
  for name in $FLOWS; do
    args="$(fargs $name)"
    last 1 bazel clean
    last 2 bazel build $args --disk_cache= --execution_log_json_file="$T/y_$name.json"
    python3 "$L/det.py" same "same checkout again, $name ($args)" "$T/x1_$name.json" "$T/y_$name.json" | say
    out="$(bazel cquery $args --output=files 2> /dev/null | sed "s|^|$W1/|" | tr '\n' ' ')"
    python3 "$L/sizes.py" "bazel-out after a clean $name build ($args)" "$(bazel info output_path 2> /dev/null)" $out | say
    python3 "$L/det.py" sizes "bytes written per mnemonic, $name" "$T/y_$name.json" | say
  done
}
smoke check
section both both
section keys keys both
section again again both
for w in "$W1" "$W2"; do (cd "$w" && bazel shutdown) || true; done
finish
