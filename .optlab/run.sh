#!/usr/bin/env bash
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc # setup-bazel names one output base, which two workspaces would share
T="$RUNNER_TEMP"; S="$GITHUB_STEP_SUMMARY"
say() { echo "$*" | tee -a "$S"; }
for v in a b; do
  repo="$BASE"; [ $v = b ] && repo="$HEAD"
  python3 "$HEAD/.optlab/gen.py" "$T/ws_$v" "$repo" --packages 3 --files 5
done
# 1. One release-like archive for both: B's tool set holds A's tools and five more.
cd "$T/ws_b"
bazel build @rules_flutter//flutter/private/tools:prebuilt_set 2>&1 | tail -3
D="bazel-bin/external/ai_rules_flutter+/flutter/private/tools/prebuilt_set"
mkdir -p "$T/set" && cp -RL "$D"/. "$T/set/" && chmod -R u+w "$T/set"; ls -l "$T/set" "$T/set/files"
tar -C "$T/set" -czf "$T/tools.tar.gz" .
python3 - "$T/set" <<'P' | tee -a "$S"
import gzip, os, sys
d = sys.argv[1] + "/files"; total = 0
for f in sorted(os.listdir(d)):
    b = open(f"{d}/{f}", "rb").read(); z = len(gzip.compress(b, 9)); total += z
    print(f"archive: {f} {len(b)} bytes, {z} compressed")
print("archive, sum of the parts compressed:", total)
P
sha=$(sha256sum "$T/tools.tar.gz" | cut -d' ' -f1)
ver=$(python3 -c "import json;print(json.load(open('$T/set/tools.json'))['flutter_version'])")
for r in "$BASE" "$HEAD"; do
  echo "{\"tools\": {\"$ver\": {\"linux-x64\": {\"url\": \"file://$T/tools.tar.gz\", \"sha256\": \"$sha\"}}}}" > "$r/rules_flutter/flutter/private/prebuilt_tools.json"
done
for v in a b; do cd "$T/ws_$v"; bazel shutdown; done
# 2. What each flow still builds of the rules' own tools, and that the tests pass.
for v in a b; do
  cd "$T/ws_$v"
  for f in "tests test fastbuild //packages/..." "app_opt build opt //app:app" "web_opt build opt //app:web"; do
    set -- $f; bazel clean
    bazel $2 -c $3 $4 --execution_log_json_file="$T/x.json" --profile="$T/p_${v}_$1.gz" 2>&1 | tail -4
    python3 "$HEAD/.optlab/logs.py" "$v $1" "$T/p_${v}_$1.gz" | head -40 || true
    grep -c '"mnemonic": *"DartCompile"' "$T/x.json" | sed "s/^/$v $1: DartCompile actions /" | tee -a "$S" || true
  done
done
A=$(cd "$T/ws_a" && bazel info -c opt bazel-bin 2>/dev/null); B=$(cd "$T/ws_b" && bazel info -c opt bazel-bin 2>/dev/null)
(cd "$T/ws_a" && bazel build -c opt //app:app //app:web 2>&1 | tail -1); (cd "$T/ws_b" && bazel build -c opt //app:app //app:web 2>&1 | tail -1)
diff -rq "$A/app/web_web" "$B/app/web_web" && say "web_web: identical"
for f in "$A"/app/*.so "$A"/app/app*; do b="$B/app/$(basename "$f")"; [ -f "$f" ] && { cmp "$f" "$b" && say "$(basename "$f"): identical" || say "$(basename "$f"): differs"; }; done
# 3. First builds: everything but the fetched repositories is gone.
cd "$GITHUB_WORKSPACE"
for f in "first_tests_3_packages test fastbuild //packages/..." "first_app_release build opt //app:app" "first_web_release build opt //app:web"; do
  set -- $f
  python3 "$AB" --name "$1" --pairs 5 --warmup 0 --prep-a "cd $T/ws_a && bazel clean" --prep-b "cd $T/ws_b && bazel clean" \
    --a "cd $T/ws_a && bazel $2 -c $3 $4" --b "cd $T/ws_b && bazel $2 -c $3 $4"
done
for v in a b; do (cd "$T/ws_$v" && bazel shutdown); done
# 4. Covering tests with the table of the repository (every tool from source).
for r in "$BASE" "$HEAD"; do git -C "$r" checkout -q -- rules_flutter/flutter/private/prebuilt_tools.json; done
cd "$HEAD/rules_flutter"
bazel test //flutter/tests:all //flutter/tests/corpus/... --test_tag_filters=-manual --build_tests_only --keep_going 2>&1 | tail -25
