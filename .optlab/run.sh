#!/usr/bin/env bash
# What the Android build of e2e/android_plugins (nine plugins) costs: clean debug, Dart edit, Kotlin edit, release.
set -euo pipefail
L="$HEAD/.optlab/lib"; O="$GITHUB_WORKSPACE/optlab-out"; source "$L/setup.sh"
cd "$BASE/rules_flutter/e2e/android_plugins"
b() { local n=$1; shift; local t0=$(date +%s.%N); bazel build -c dbg --profile="$O/$n.json.gz" "$@" >"$O/$n.log" 2>&1 || { tail -60 "$O/$n.log"; exit 1; }; echo "**$n**: $(echo "$(date +%s.%N)-$t0" | bc) s" | sum; python3 "$L/prof.py" "$O/$n.json.gz" --packages | sum; }
b fetch --nobuild //:app //:app_apk //:app_release_apk //:app_release_bundle
bazel shutdown
b analysis-cold --nobuild //:app //:app_apk
b clean-app --execution_log_json_file=/tmp/clean.json //:app
python3 "$L/execlog.py" /tmp/clean.json | sum
b clean-apk --execution_log_json_file=/tmp/apk.json //:app_apk
python3 "$L/execlog.py" /tmp/apk.json | sum
ls -laL bazel-bin/*.apk bazel-bin/app_dart.zip bazel-bin/app_assets.zip | sum
unzip -v bazel-bin/app_apk.apk | sort -k1,1 -n -r | head -40 | sum
K=android/app/src/main/kotlin/dev/rdf/counter/MainActivity.kt; cat $K
for i in 1 2 3; do sed -i "s|^void main() {.*|void main() { print('edit $i');|" lib/main.dart; b dart-app-$i //:app; done
for i in 1 2 3; do sed -i "s|^void main() {.*|void main() { print('edit a$i');|" lib/main.dart; b dart-apk-$i //:app_apk; done
echo 'class Extra { fun f(): Int = 0 }' >> $K
b kotlin-warm //:app //:app_apk
for i in 1 2 3; do sed -i "s|fun f(): Int = .*|fun f(): Int = $i }|" $K; b kotlin-app-$i //:app; done
for i in 4 5 6; do sed -i "s|fun f(): Int = .*|fun f(): Int = $i }|" $K; b kotlin-apk-$i //:app_apk; done
free -m | sum; ps -eo rss,etimes,args --sort=-rss | cut -c1-150 | head -20 | sum
b clean-release --execution_log_json_file=/tmp/rel.json //:app_release_apk //:app_release_bundle
python3 "$L/execlog.py" /tmp/rel.json | sum
sed -i "s|fun f(): Int = .*|fun f(): Int = 99 }|" $K; b kotlin-release //:app_release_apk
sed -i "s|^void main() {.*|void main() { print('edit r');|" lib/main.dart; b dart-release //:app_release_apk
