# The APK signed in place, with the kernel packed directly, installed and run on the emulator.
sudo chmod 666 /dev/kvm; cd "$HEAD/rules_flutter/e2e/integration_android"; rc=0; bazel test --test_output=all //:app_test >/tmp/t.log 2>&1 || rc=$?
grep -E "booted in|PASS|FAIL|passed|^ERROR" /tmp/t.log | cut -c1-160 | head -14 | sum; [ $rc = 0 ] || tail -80 /tmp/t.log; bazel shutdown; exit $rc
