# A whole Android integration test: where its time goes, and the same steps on a cold and on a restored device.
W="$BASE/rules_flutter/e2e/integration_android"; cd "$W"; sudo chmod 666 /dev/kvm
bz build -c dbg //:app_test
for i in 1 2 3; do bazel test -c dbg --nocache_test_results --test_output=all //:app_test >/tmp/t.log 2>&1 && x=PASS || x=FAIL; echo "run $i: $x $(grep -E "booted in|PASSED in|FAILED in" /tmp/t.log | tr '\n' ' ')" | sum; [ $x = PASS ] || tail -60 /tmp/t.log; done
A=$(find -L bazel-bin/ -maxdepth 2 -name "*.apk" | head -20); echo "$A"; ls -laL $A
APK=$(echo "$A" | grep app_test | head -1); B=$(ls -d "$ANDROID_HOME"/build-tools/*/aapt2 | tail -1); P=$("$B" dump packagename "$APK"); echo "$APK $P"; cp -L "$APK" /tmp/app.apk
bazel shutdown; python3 "$L/boot.py" "$(cat /tmp/runtime-repo)" 5 /tmp/app.apk "$P"
