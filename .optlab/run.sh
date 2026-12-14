#!/usr/bin/env bash
# H20: a release also carries the five Dart tools of tests, profile/release and web builds, which each user compiles today.
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc # setup-bazel names one output base, which two workspaces would share
T="$RUNNER_TEMP"; L="$HEAD/.optlab"; S="$GITHUB_STEP_SUMMARY"
. "$L/sections.sh"
TABLE=rules_flutter/flutter/private/prebuilt_tools.json
FLOWS="tests,test,fastbuild,//packages/... app_opt,build,opt,//app:app web_opt,build,opt,//app:web"

check() {
  python3 "$AB" --name smoke_ab --pairs 2 --warmup 0 --a true --b true > /dev/null
  python3 "$L/gen.py" "$T/ws_a" "$BASE" --packages 1 --files 5; python3 "$L/gen.py" "$T/ws_b" "$HEAD" --packages 1 --files 5
  cd "$T/ws_b"; last 1 bazel build --nobuild //packages/... //app:app //app:web; last 1 bazel build --nobuild @rules_flutter//flutter/private/tools:prebuilt_set
}
archive() { # one release-like archive for both: it holds A's tools and five more
  cd "$T/ws_b"
  last 2 bazel build @rules_flutter//flutter/private/tools:prebuilt_set
  local d="bazel-bin/external/ai_rules_flutter+/flutter/private/tools/prebuilt_set" sha ver r
  mkdir -p "$T/set"; cp -RL "$d"/. "$T/set/"; chmod -R u+w "$T/set"; ls -l "$T/set" "$T/set/files"
  tar -C "$T/set" -czf "$T/tools.tar.gz" .
  python3 - "$T/set" <<'P' | tee -a "$S"
import gzip, os, sys
d = sys.argv[1] + "/files"; total = 0
for f in sorted(os.listdir(d)):
    b = open(f"{d}/{f}", "rb").read(); z = len(gzip.compress(b, 9)); total += z
    print(f"archive: {f} {len(b)} bytes, {z} compressed")
print("archive, sum of the parts compressed:", total)
P
  sha=$(sha256sum "$T/tools.tar.gz" | cut -d' ' -f1); ver=$(python3 -c "import json;print(json.load(open('$T/set/tools.json'))['flutter_version'])")
  for r in "$BASE" "$HEAD"; do
    echo "{\"tools\": {\"$ver\": {\"linux-x64\": {\"url\": \"file://$T/tools.tar.gz\", \"sha256\": \"$sha\"}}}}" > "$r/$TABLE"
  done
  bazel shutdown
}
flows() { # what each flow still builds of the rules' own tools
  local v f n c m t
  for v in a b; do
    cd "$T/ws_$v"
    for f in $FLOWS; do
      IFS=, read -r n c m t <<< "$f"
      bazel clean > /dev/null 2>&1
      last 4 bazel "$c" -c "$m" "$t" --execution_log_json_file="$T/x.json" --profile="$T/p.gz"
      python3 "$L/logs.py" "$v $n" "$T/p.gz" > "$T/table.txt"; head -24 "$T/table.txt"
      python3 - "$v $n" "$T/x.json" <<'P' | tee -a "$S"
import re, sys
b = open(sys.argv[2]).read(); m = re.findall(r'"mnemonic": *"(\w+)"', b)
print(f"{sys.argv[1]}: {len(m)} spawns, {sum(x.startswith('DartCompile') for x in m)} of them DartCompile, {sum(x.startswith('Dart') for x in m)} of a Dart mnemonic")
P
    done
    last 1 bazel build -c opt //app:app //app:web; mkdir -p "$T/out_$v"
    cp -RL "$(bazel info -c opt bazel-bin 2> /dev/null)/app" "$T/out_$v/"
  done
  diff -rq "$T/out_a" "$T/out_b" > "$T/diff.txt" || true
  echo "outputs of //app:app and //app:web: $(find "$T/out_a" -type f | wc -l) files, $(wc -l < "$T/diff.txt") differ" | tee -a "$S"; head -20 "$T/diff.txt"
}
timing() { # NAME COMMAND MODE TARGET: everything but the fetched repositories is gone
  python3 "$AB" --name "$1" --pairs 5 --warmup 0 --prep-a "cd $T/ws_a && bazel clean" --prep-b "cd $T/ws_b && bazel clean" \
    --a "cd $T/ws_a && bazel $2 -c $3 $4" --b "cd $T/ws_b && bazel $2 -c $3 $4"
}
time_test() { timing first_test_run test fastbuild //packages/...; }
time_app() { timing first_app_release build opt //app:app; }
covering() { # with the table of the repository: every tool from source
  local v r; for v in a b; do (cd "$T/ws_$v" && bazel shutdown); done
  for r in "$BASE" "$HEAD"; do git -C "$r" checkout -q -- "$TABLE"; done
  cd "$HEAD/rules_flutter"
  last 25 bazel test --output_groups=-dart_analyze,-dart_format //flutter/tests:all //flutter/tests/corpus/... --test_tag_filters=-manual --build_tests_only --keep_going
}
smoke check
section archive archive
section flows flows archive
section time_test time_test archive
section time_app time_app archive
section covering covering
finish
