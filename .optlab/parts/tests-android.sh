# Covering tests of the Android prototypes, all of them together (so a red test needs a second look at which one).
t() { (cd "$HEAD/rules_flutter/$1"; shift; rc=0; bazel test --build_tests_only -k "$@" >/tmp/t.log 2>&1 || rc=$?; echo "$PWD $*: exit $rc" | sed 's|.*/rules_flutter/||' | sum; grep -E "^ERROR|^//.*(FAILED|TIMEOUT|NO STATUS|PASSED)|^Executed" /tmp/t.log | cut -c1-260 | tail -40 | sum; [ $rc = 0 ] || tail -60 /tmp/t.log; bazel shutdown; exit $rc); }
r=0
t e2e/android_plugins -c dbg //:app_test //:app_release_test //:app_release_armeabi_v7a_test //:app_release_x86_64_test || r=1
t . //flutter/private/android_model/... || r=1
t e2e/android_agp8 //... || r=1
t e2e/android_modules //... || r=1
exit $r
