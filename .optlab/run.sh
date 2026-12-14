#!/usr/bin/env bash
# The Android tool's actions: A a JVM pool per mnemonic and a fresh JVM for each small action, B one worker pool for all, C one multiplexed JVM.
set -euo pipefail
source "$HEAD/.optlab/lib/sides.sh"
L="$HEAD/.optlab/lib"; O="$GITHUB_WORKSPACE/optlab-out"; mkdir -p "$O"; source "$L/setup.sh"
printf 'build --disk_cache=/tmp/disk\nbuild --modify_execution_info=Rdf.*=+no-cache\n' >> ~/.bazelrc
cp -r "$HEAD" "$GITHUB_WORKSPACE/headc"; patch -d "$GITHUB_WORKSPACE/headc" -p1 < "$HEAD/.optlab/multiplex.patch"
W=rules_flutter/e2e/android_plugins
export VARIANTS="A=$BASE/$W B=$HEAD/$W C=$GITHUB_WORKSPACE/headc/$W"
bz() { bazel "$@" >/tmp/b.log 2>&1 || { tail -80 /tmp/b.log; exit 1; }; }
for v in $VARIANTS; do k=${v%%=*}; cd "${v#*=}"; bz build -c dbg //:app //:app_apk
  (cd -P bazel-out/k8-dbg/bin && find . -type f \( -name "*.apk" -o -name "*.zip" -o -name "*.globals" -o -name "*.so" -o -name "*.ap_" -o -name "*.xml" -o -name "*.jar" -o -name "*.txt" -o -name "*.json" \) -not -path "*.runfiles/*" -not -name "*params*" | sort | xargs sha256sum) > /tmp/out$k
  bazel shutdown; done
for k in B C; do echo "Outputs A against $k: $(wc -l < /tmp/outA) files, $(diff /tmp/outA /tmp/out$k | grep -c '^>' || true) differ" | sum; diff /tmp/outA /tmp/out$k | head -20 || true; done
# Only the Rdf actions run again; every worker starts cold, as in a clean build.
python3 "$L/multi.py" "Every Rdf action of a debug build, cold workers" 5 0 "for v in \$VARIANTS; do (cd \"\${v#*=}\"; bazel shutdown); done; bazel clean; bazel build --nobuild -c dbg //:app //:app_apk" \
  "bazel build -c dbg --profile=$O/\$(echo \$PWD | md5sum | cut -c1-6).json.gz //:app //:app_apk" 
for v in $VARIANTS; do cd "${v#*=}"; f="$O/$(echo $PWD | md5sum | cut -c1-6).json.gz"; echo "#### ${v%%=*}: last round" | sum; python3 "$L/prof.py" "$f" | grep -E "mnemonic|Rdf|---" | sum; bazel shutdown; done
cd "$HEAD/$W"; bazel test -c dbg //:app_test 2>&1 | tail -6 | sum; bazel shutdown
cd "$HEAD/rules_flutter/e2e/android_agp8"; bazel test $(bazel query 'kind(java_test, //:*)' 2>/dev/null) 2>&1 | tail -6 | sum; bazel shutdown
K=android/app/src/main/kotlin/dev/rdf/counter/MainActivity.kt
for v in $VARIANTS; do cd "${v#*=}"; echo 'class Extra { fun f(): Int = 0 }' >> $K; done
ALL="$VARIANTS"
for o in B C; do for v in $ALL; do (cd "${v#*=}"; bazel shutdown); done
export VARIANTS="$(echo $ALL | tr ' ' '\n' | grep -E "^(A|$o)=" | paste -sd' ')"
python3 "$L/multi.py" "Kotlin edit, whole debug APK, warm, A against $o" 10 3 "sed -i \"s|fun f(): Int = .*|fun f(): Int = \$RANDOM }|\" $K" "bazel build --disk_cache= -c dbg //:app //:app_apk"
done
