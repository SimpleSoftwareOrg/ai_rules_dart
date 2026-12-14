# R8 in a fresh JVM (every release build of a CI job): JVM flags. The same for L8 and the app bundle, which use the C1-only `tool_once`.
cd "$BASE/rules_flutter/e2e/android_plugins"; echo "common --remote_download_outputs=all" >> ~/.bazelrc
bz build -c dbg --materialize_param_files --profile="$O/release.json.gz" //:app_release_apk //:app_release_bundle @android_model//:tool_deploy.jar
OB=$(bazel info output_base 2>/dev/null); XR=$(bazel info -c dbg execution_root 2>/dev/null); python3 "$L/prof.py" "$O/release.json.gz" | grep -E "RdfR8|RdfL8|RdfBundle" | sum
JAVA=$(ls -d "$OB"/external/*remotejdk25_linux/bin/java "$OB"/external/*remotejdk*25*/bin/java 2>/dev/null | head -1)
cp "$XR/$(bazel cquery -c dbg --output=files @android_model//:tool_deploy.jar 2>/dev/null)" /tmp/A.jar; bazel shutdown
mkdir -p /tmp/exec; for f in "$XR"/*; do ln -sfn "$f" /tmp/exec/; done; rm -f /tmp/exec/external; ln -sfn "$OB/external" /tmp/exec/external; cd /tmp/exec
for n in r8 l8 bundle; do P=$(grep -lx "$n" $(find bazel-out/ -name "*.params" -size -2000k) | head -1); [ -n "$P" ] || { echo "no $n"; continue; }; echo "$n: $P"
  awk -v n="$n" 'p{k=split($0,a,"/"); $0="/tmp/o/@SIDE@/"n"/"NR"-"a[k]; p=0} /^--out/{p=1} {print}' "$P" > "/tmp/$n.tpl"; done
python3 "$L/coldflags.py" "$JAVA" /tmp/A.jar | sum
