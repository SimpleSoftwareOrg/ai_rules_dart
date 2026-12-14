# RdfApk: the APK Signature Scheme v2 block written into the file being packed (B) against pack + ApkSigner copy (A).
cd "$BASE/rules_flutter/e2e/android_plugins"
bz build -c dbg --materialize_param_files //:app //:app_apk @android_model//:tool_deploy.jar
OB=$(bazel info output_base 2>/dev/null); XR=$(bazel info -c dbg execution_root 2>/dev/null)
JAVA=$(ls -d "$OB"/external/*remotejdk25_linux/bin/java "$OB"/external/*remotejdk*25*/bin/java 2>/dev/null | head -1); "$JAVA" -version 2>&1 | sum
cp "$(bazel cquery -c dbg --output=files @android_model//:tool_deploy.jar 2>/dev/null | sed "s|^|$XR/|")" /tmp/A.jar
cd "$HEAD/rules_flutter/e2e/android_plugins"
bz build -c dbg @android_model//:tool_deploy.jar
cp "$(bazel info -c dbg execution_root 2>/dev/null)/$(bazel cquery -c dbg --output=files @android_model//:tool_deploy.jar 2>/dev/null)" /tmp/B.jar
cmp /tmp/A.jar /tmp/B.jar && { echo "same jar"; exit 1; } || true
mkdir -p /tmp/exec; for f in "$XR"/*; do ln -sfn "$f" /tmp/exec/; done; rm -f /tmp/exec/external; ln -sfn "$OB/external" /tmp/exec/external
cd /tmp/exec; P=$(find bazel-out/ -name "*.apk-*.params" -path "*android_plugins*" -o -name "app*.apk-*.params" | sort -u); echo "$P"
{ echo "| action | output | A median | B median | B-A | IQR of A | B faster | p | outputs |"; echo "|---|---|---|---|---|---|---|---|---|"; } | sum
for n in app_apk app_split_dart; do f=$(echo "$P" | grep "/$n.apk-" | head -1); [ -n "$f" ] || { echo "no $n"; continue; }
  python3 "$L/worker_ab.py" --name "$n" --pairs 21 --java "$JAVA" --a /tmp/A.jar --b /tmp/B.jar --params "$f" | sum; done
cp /tmp/wab/app_apk/b/out.apk /tmp/b.apk; "$ANDROID_HOME/build-tools/36.0.0/apksigner" verify --verbose --min-sdk-version 24 /tmp/b.apk | head -8 | sum
cd "$BASE/rules_flutter/e2e/android_plugins"; bz build -c dbg //:app //:app_apk
E1='sed -i "s|^void main() {.*|void main() { print('"'"'edit $RANDOM$RANDOM'"'"');|" lib/main.dart'
bz build -c dbg //:app //:app_apk; cd $HEAD/rules_flutter/e2e/android_plugins; bz build -c dbg //:app //:app_apk
for t in //:app_apk; do python3 "$AB" --name "Dart edit, bazel build $t" --pairs 11 --warmup 2 \
  --prep-a "cd $BASE/rules_flutter/e2e/android_plugins; $E1" --prep-b "cd $HEAD/rules_flutter/e2e/android_plugins; $E1" \
  --a "cd $BASE/rules_flutter/e2e/android_plugins; bazel build --disk_cache= -c dbg $t" --b "cd $HEAD/rules_flutter/e2e/android_plugins; bazel build --disk_cache= -c dbg $t"; done
