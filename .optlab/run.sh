#!/usr/bin/env bash
# The pin's jars as Java dependencies: A java_import with an interface jar each, B the jars themselves.
set -euo pipefail
source "$HEAD/.optlab/lib/sides.sh"
L="$HEAD/.optlab/lib"; O="$GITHUB_WORKSPACE/optlab-out"; mkdir -p "$O"; source "$L/setup.sh"
printf 'build --disk_cache=/tmp/disk\nbuild --modify_execution_info=^(JavaIjar|Javac|Turbine|KotlinCompile)$=+no-cache\n' >> ~/.bazelrc
bz() { bazel "$@" >/tmp/b.log 2>&1 || { tail -80 /tmp/b.log; exit 1; }; }
W=rules_flutter/e2e/android_plugins; export VARIANTS="A=$BASE/$W B=$HEAD/$W"
for v in $VARIANTS; do k=${v%%=*}; cd "${v#*=}"; bz build -c dbg //:app //:app_apk
  (cd -P bazel-out/k8-dbg/bin && find . -type f \( -name "*.apk" -o -name "*.zip" -o -name "*.globals" -o -name "*.so" \) -not -path "*.runfiles/*" | sort | xargs sha256sum) > /tmp/out$k
  echo "$k: interface jars $(find -L bazel-out/ -name "*-ijar.jar" -not -path "*.runfiles/*" 2>/dev/null | wc -l), output tree $(du -sm "$(bazel info output_path 2>/dev/null)" | cut -f1) MB" | sum
  bazel shutdown; done
echo "APKs, dex archives, libraries A against B: $(wc -l < /tmp/outA) files, $(diff /tmp/outA /tmp/outB | grep -c '^>' || true) differ" | sum; diff /tmp/outA /tmp/outB | head -20 || true
python3 "$L/multi.py" "Clean debug build, Java and Kotlin compiles and interface jars run, the rest from the disk cache" 5 0 "for v in \$VARIANTS; do (cd \"\${v#*=}\"; bazel shutdown); done; bazel clean; bazel build --nobuild -c dbg //:app //:app_apk" \
  "bazel build -c dbg --profile=$O/\$(echo \$PWD | md5sum | cut -c1-6).json.gz //:app //:app_apk"
for v in $VARIANTS; do cd "${v#*=}"; f="$O/$(echo $PWD | md5sum | cut -c1-6).json.gz"; echo "#### ${v%%=*}: last round" | sum; python3 "$L/prof.py" "$f" | head -14 | sum; done
K=android/app/src/main/kotlin/dev/rdf/counter/MainActivity.kt
for v in $VARIANTS; do cd "${v#*=}"; echo 'class Extra { fun f(): Int = 0 }' >> $K; done
python3 "$L/multi.py" "Kotlin edit, split APKs, warm" 10 3 "sed -i \"s|fun f(): Int = .*|fun f(): Int = \$RANDOM }|\" $K" "bazel build --disk_cache= -c dbg //:app"
cd "$BASE/$W"; bazel shutdown; cd "$HEAD/$W"; bazel test -c dbg //:app_test 2>&1 | tail -5 | sum; bz build -c dbg //:app_release_apk; bazel shutdown
cd "$HEAD/rules_flutter/e2e/android_agp8"; bazel test //... 2>&1 | tail -10 | sum; bazel shutdown
cd "$HEAD/rules_flutter/e2e/android_modules"; bazel test //... 2>&1 | tail -10 | sum
