# One multiplexed worker JVM for every Rdf action (B) against a pool per mnemonic and a fresh JVM per small action (A): warm edits, and the tests.
W=rules_flutter/e2e/android_plugins; export VARIANTS="A=$BASE/$W B=$HEAD/$W"; K=android/app/src/main/kotlin/dev/rdf/counter/MainActivity.kt
for v in $VARIANTS; do cd "${v#*=}"; echo 'class Extra { fun f(): Int = 0 }' >> $K; bz build -c dbg //:app //:app_apk; bazel shutdown; done
python3 "$L/blocks.py" "Kotlin edit, whole debug APK, warm" 10 3 "sed -i \"s|fun f(): Int = .*|fun f(): Int = \$RANDOM }|\" $K" "bazel build --disk_cache= -c dbg //:app //:app_apk"
free -m | sum
cd "$HEAD/$W"; bazel test -c dbg //:app_test //:app_release_test 2>&1 | grep -E "^//|^Executed|ERROR" | sum; bazel shutdown
cd "$HEAD/rules_flutter/e2e/android_agp8"; bazel test --build_tests_only //... 2>&1 | grep -E "^//|^Executed|ERROR" | sum
