# RdfR8 as a warm worker: no partition map (written, then deleted), dex kept in memory and deflated in parallel (B) against main (A).
cd "$BASE/rules_flutter/e2e/android_plugins"
bz build -c dbg --materialize_param_files --profile="$O/release.json.gz" //:app_release_apk //:app_release_bundle @android_model//:tool_deploy.jar
python3 "$L/prof.py" "$O/release.json.gz" | head -40 | sum
OB=$(bazel info output_base 2>/dev/null); XR=$(bazel info -c dbg execution_root 2>/dev/null)
JAVA=$(ls -d "$OB"/external/*remotejdk25_linux/bin/java "$OB"/external/*remotejdk*25*/bin/java 2>/dev/null | head -1)
cp "$XR/$(bazel cquery -c dbg --output=files @android_model//:tool_deploy.jar 2>/dev/null)" /tmp/A.jar
mkdir -p /tmp/exec; for f in "$XR"/*; do ln -sfn "$f" /tmp/exec/; done; rm -f /tmp/exec/external; ln -sfn "$OB/external" /tmp/exec/external
cd "$HEAD/rules_flutter/e2e/android_plugins"; bz build -c dbg @android_model//:tool_deploy.jar
cp "$(bazel info -c dbg execution_root 2>/dev/null)/$(bazel cquery -c dbg --output=files @android_model//:tool_deploy.jar 2>/dev/null)" /tmp/B.jar
bazel shutdown; (cd "$BASE/rules_flutter/e2e/android_plugins" && bazel shutdown)
cd /tmp/exec; P=$(grep -lx r8 $(find bazel-out/ -name "*.params" -path "*r8*") | head -1); ls -la $P; wc -l "$P"; df -h / | sum
{ echo "| action | outputs | A median | B median | B-A | IQR of A | B faster | p | outputs |"; echo "|---|---|---|---|---|---|---|---|---|"; } | sum
python3 "$L/worker_ab_multi.py" --name "RdfR8, app with 9 plugins, warm worker" --pairs 6 --warmup 1 --java "$JAVA" --a /tmp/A.jar --b /tmp/B.jar --params "$P" --differ | sum
cd "$HEAD/rules_flutter/e2e/android_plugins"; rc=0; bazel test -c dbg //:app_release_test >/tmp/t.log 2>&1 || rc=$?; grep -E "^//|^Executed|^ERROR" /tmp/t.log | sum; bazel shutdown; exit $rc
