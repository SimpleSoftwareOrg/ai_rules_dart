#!/usr/bin/env bash
# Task 2b: dart2js started from its own front end's kernel (the backend alone), against the whole compile. Before: task 2, the edit loop of a web integration test (e2e/integration_web, dart2js, default -c fastbuild: -O1 --no-minify, no
# source maps), ~22 s per edit, all dart2js. What it needs from a whole-program compile, and what can be skipped:
#   O1: the target as it is;  O0: the same target with optimization_level_js = "0" (same language semantics, every check kept)
# plus where the time of one edit goes (spawns), and the dart2js phases (front end against the rest) of each, replayed by hand.
# Main's rules only ($BASE): nothing in the rules changes, the second target is the attribute users have today.
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc
export T="$RUNNER_TEMP" L="$HEAD/.optlab" S="$GITHUB_STEP_SUMMARY" SECTION_LIMIT=900 SMOKE_LIMIT=400
. "$L/sections.sh"
say() { tee -a "$S"; }
W="$T/it"
itedit() { echo "// edit $RANDOM$RANDOM" >> "$1/integration_test/app_test.dart"; }
export -f itedit
check() {
  for f in it_ws multi count replay; do python3 -m py_compile "$L/$f.py"; done
  python3 "$L/it_ws.py" "$W" "$BASE"
  python3 - "$W/BUILD.bazel" << 'EOF'
import re, sys
p = sys.argv[1]; s = open(p).read()
m = re.search(r"flutter_integration_test\(\n    name = \"app_test\",.*?\n\)\n", s, re.S); assert m
s += "\n" + m.group(0).replace('name = "app_test"', 'name = "app_test_o0"').replace("    deps = [", '    optimization_level_js = "0",\n    deps = [', 1)
open(p, "w").write(s)
EOF
  tail -22 "$W/BUILD.bazel"
  cd "$W"; last 2 bazel build --nobuild //:app_test //:app_test_o0
}
first() {
  cd "$W"; local s=$SECONDS
  last 3 bazel test //:app_test //:app_test_o0 --test_output=errors
  echo "first build and test of both: $((SECONDS - s)) s" | say
  for t in app_test app_test_o0; do echo "$t: $(grep -c . bazel-testlogs/$t/test.log) log lines, $(grep -m1 -oiE 'all tests passed|[0-9]+ tests? passed|PASS' bazel-testlogs/$t/test.log || echo '?'); js $(du -sbL bazel-bin/${t}_dart2js | cut -f1) bytes, bundle $(du -sbL bazel-bin/${t}_web | cut -f1) bytes" | say; done
  bazel aquery 'mnemonic("FlutterDart2JS", //:app_test + //:app_test_o0)' --output=text 2> /dev/null | grep -oE "Mnemonic: \w+|-O[0-9]|--(no-)?minify|--enable-asserts|--no-source-maps|--native-null-assertions" | sort | uniq -c | tr '\n' ' ' | say
}
spawns() { # one edit of each: what runs and how long
  cd "$W"; local t
  for t in app_test app_test_o0; do
    itedit "$W"; last 2 bazel test //:$t --execution_log_json_file="$T/x_$t.json" --profile="$T/p_$t.gz"
    python3 "$L/count.py" "$t, one edit of the test" "$T/x_$t.json" | say
  done
}
dill() { # the backend alone: dart2js started from the front end's kernel, against the whole compile, 3 rounds each
  cd "$W"; local root t i; root="$(bazel info execution_root 2> /dev/null)"
  for t in app_test app_test_o0; do
    for i in 1 2 3; do
      REPLAY_ARGV=$([ $i = 1 ] && echo 1 || true) python3 "$L/replay.py" "$T/x_$t.json" "$root" ":$t" "$T/w${i}_$t" "$t round $i: whole compile (as the action)" | say
      python3 "$L/replay.py" "$T/x_$t.json" "$root" ":$t" "$T/c${i}_$t" "$t round $i: front end only (--cfe-only)" --cfe-only | say
      REPLAY_ARGV=$([ $i = 1 ] && echo 1 || true) python3 "$L/replay.py" "$T/x_$t.json" "$root" ":$t" "$T/d${i}_$t" "$t round $i: dart2js from that kernel" --direct --main "$T/c${i}_$t/app.dill" | say || true
      python3 "$L/replay.py" "$T/x_$t.json" "$root" ":$t" "$T/e${i}_$t" "$t round $i: whole compile, plain dart compile js (no wrapper)" --direct | say || true
      cmp "$T/e${i}_$t/main.dart.js" "$T/d${i}_$t/main.dart.js" && echo "$t round $i: from the kernel = plain whole compile, byte-identical" | say || echo "$t round $i: from the kernel DIFFERS from the plain whole compile" | say
      cmp "$T/w${i}_$t/main.dart.js" "$T/d${i}_$t/main.dart.js" && echo "$t round $i: from the kernel = the action's whole compile, byte-identical" | say || echo "$t round $i: from the kernel DIFFERS from the action's compile" | say
    done
  done
}
smoke check
section first first
section spawns spawns first
section dill dill spawns
cd "$W" && bazel shutdown || true
finish
