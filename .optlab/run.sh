#!/usr/bin/env bash
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc # setup-bazel names one output base, which two workspaces would share
T="$RUNNER_TEMP"; S="$GITHUB_STEP_SUMMARY"; OUT="$GITHUB_WORKSPACE/optlab-out"
say() { echo "$*" | tee -a "$S"; }
for v in a b; do
  repo="$BASE"; [ $v = b ] && repo="$HEAD"
  python3 "$HEAD/.optlab/gen.py" "$T/ws_$v" "$repo" --packages 2 --files 5
done
# 1. A release-like table, for both sides.
cd "$T/ws_a"; RC="$T/repo_cache"
bazel build --repository_cache="$RC" @rules_flutter//flutter/private/tools:prebuilt_set 2>&1 | tail -2
cp -RL "bazel-bin/external/ai_rules_flutter+/flutter/private/tools/prebuilt_set" "$T/set"; chmod -R u+w "$T/set"; ls -l "$T/set/files"
tar -C "$T/set" -czf "$T/tools.tar.gz" .; sha=$(sha256sum "$T/tools.tar.gz" | cut -d' ' -f1)
ver=$(python3 -c "import json;print(json.load(open('$T/set/tools.json'))['flutter_version'])")
for r in "$BASE" "$HEAD"; do
  echo "{\"tools\": {\"$ver\": {\"linux-x64\": {\"url\": \"file://$T/tools.tar.gz\", \"sha256\": \"$sha\"}}}}" > "$r/rules_flutter/flutter/private/prebuilt_tools.json"
done
bazel shutdown
# 2. First builds in an empty output base. Every download but the asset tool's pub archives comes from the cache.
python3 - "$BASE/rules_flutter/flutter/private/flutter_assets_tool_versions.bzl" "$ver" > "$T/shas" <<'P'
import re, sys
s = open(sys.argv[1]).read(); i = s.index(f'    "{sys.argv[2]}": struct('); j = s.find('\n    "3.', i + 5)
print("\n".join(re.findall(r'sha256 = "([0-9a-f]{64})"', s[i:j if j > 0 else None])))
P
say "archives of the asset tool's closure: $(wc -l < "$T/shas")"
G="--repository_cache=$RC --repo_contents_cache="
for v in a b; do (cd "$T/ws_$v" && bazel --output_base="$T/ob_$v" build $G --nobuild //packages/pkg0:a_test 2>&1 | tail -2; bazel --output_base="$T/ob_$v" shutdown); done
for h in $(cat "$T/shas"); do du -b "$RC/content_addressable/sha256/$h/file" 2>/dev/null; done | awk '{s+=$1} END {print "bytes of those archives:", s, "in", NR}' | tee -a "$S"
for v in a b; do say "$v: $(ls -d "$T/ob_$v"/external/*assets_tool* | grep -v '@' | xargs -n1 basename | tr '\n' ' ') files: $(find "$T/ob_$v"/external/*assets_tool*/ -type f | wc -l)"; done
prep() { echo "chmod -R u+w $T/ob_$1; rm -rf $T/ob_$1; for h in \$(cat $T/shas); do rm -rf $RC/content_addressable/sha256/\$h; done"; }
cd "$GITHUB_WORKSPACE"
B() { echo "cd $T/ws_$1 && bazel --output_base=$T/ob_$1 build $G --nobuild //packages/pkg0:a_test --profile=$T/p_$1.gz --noslim_profile && bazel --output_base=$T/ob_$1 shutdown"; }
python3 "$AB" --name first_analysis_of_a_test --pairs 6 --warmup 0 --prep-a "$(prep a)" --prep-b "$(prep b)" --a "$(B a)" --b "$(B b)"
for v in a b; do cp "$T/p_$v.gz" "$OUT/first_$v.profile.gz"; python3 - "$T/p_$v.gz" "$v" <<'P' | tee -a "$S"
import gzip, json, sys
ev = [e for e in json.load(gzip.open(sys.argv[1]))["traceEvents"] if e.get("ph") == "X" and e.get("dur", 0) > 4e5 and ("REPOSITORY" in e.get("cat", "").upper() or "fetch" in e["name"].lower())]
for e in sorted(ev, key=lambda e: -e["dur"])[:16]: print(sys.argv[2], f'{e["ts"]/1e6:7.2f} +{e["dur"]/1e6:6.2f} s', e["cat"], e["name"][:110])
P
done
# 3. The same bundles: a test's, a release app's and a web app's (its service worker comes from the same files).
for v in a b; do (cd "$T/ws_$v" && bazel --output_base="$T/ob_$v" build $G -c opt //app:app //app:web 2>&1 | tail -2); done
A=$(cd "$T/ws_a" && bazel --output_base="$T/ob_a" info $G -c opt bazel-bin 2>/dev/null); B=$(cd "$T/ws_b" && bazel --output_base="$T/ob_b" info $G -c opt bazel-bin 2>/dev/null)
diff -rq "$A/app/web_web" "$B/app/web_web" && say "web_web: identical, $(find -L "$B/app/web_web" -type f | wc -l) files"
d=$(cd "$A/app" && ls -d *flutter_assets* | head -1); diff -rq "$A/app/$d" "$B/app/$d" && say "$d: identical, $(find -L "$B/app/$d" -type f | wc -l) files"
(cd "$T/ws_b" && bazel --output_base="$T/ob_b" test $G //packages/pkg0:a_test 2>&1 | tail -3)
for v in a b; do (cd "$T/ws_$v" && bazel --output_base="$T/ob_$v" shutdown); done
# 4. Covering tests, with the repository's empty table.
git -C "$HEAD" checkout -q -- rules_flutter/flutter/private/prebuilt_tools.json
cd "$HEAD/rules_flutter"
bazel test //flutter/tests:all --test_tag_filters=-manual --build_tests_only --keep_going 2>&1 | tail -12
