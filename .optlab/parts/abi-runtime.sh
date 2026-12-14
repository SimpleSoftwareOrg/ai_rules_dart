# Does an AOT app find its code asset with the merged mapping? The emulator test of e2e/integration_android in release mode: main, then the prototype.
sudo chmod 666 /dev/kvm; bad=0
for s in BASE HEAD; do cd "${!s}/rules_flutter/e2e/integration_android"; x=PASS; bazel test -c opt --test_output=all //:app_test >/tmp/t.log 2>&1 || x=FAIL; cp /tmp/t.log "$O/aot-$s.log"
  echo "$s -c opt: $x; $(grep -E "booted in|PASS|FAIL|passed|ERROR" /tmp/t.log | cut -c1-160 | head -14 | tr '\n' ' ')" | sum; for f in bazel-bin/*android_apk.apk; do unzip -l "$f" | grep -E "libapp.so|kernel_blob|NativeAssets" | sum; done; [ $x = PASS ] || { [ $s = BASE ] || bad=1; tail -60 /tmp/t.log; }; bazel shutdown; done
exit $bad
