# Android integration test: the app as a flutter_application with modular debug kernels (B) against its own rule and a whole-program kernel (A).
A="$BASE/rules_flutter/e2e/integration_android" B="$HEAD/rules_flutter/e2e/integration_android"; sudo chmod 666 /dev/kvm
for s in A B; do cd "${!s}"; bz build --profile="$O/ia-clean-$s.json.gz" //:app_test; echo "#### clean build, $s (B reads A's disk cache)" | sum; python3 "$L/prof.py" "$O/ia-clean-$s.json.gz" | grep -E "mnemonic|---|Kernel|Outline|Flutter|RdfApk|RdfZip" | sum
  bazel test --test_output=all //:app_test >/tmp/t.log 2>&1 && x=PASS || x=FAIL; echo "$s test: $x $(grep -E "booted in|PASS|FAIL|passed" /tmp/t.log | head -12 | tr '\n' ' ')" | sum; [ $x = PASS ] || { tail -80 /tmp/t.log; [ $s = A ]; }; bazel shutdown; done
E1='echo "String edit$RANDOM$RANDOM() => \"$RANDOM\";" >> lib/main.dart' E2='echo "String edit$RANDOM$RANDOM() => \"$RANDOM\";" >> integration_test/app_test.dart'
export VARIANTS="A=$A B=$B"
python3 "$L/blocks.py" "Android integration test, build after an edit of the app" 10 2 "$E1" "bazel build --disk_cache= //:app_test"
python3 "$L/blocks.py" "Android integration test, build after an edit of the test" 6 2 "$E2" "bazel build --disk_cache= //:app_test"
for s in A B; do cd "${!s}"; eval "$E1"; bz build --disk_cache= --profile="$O/ia-edit-$s.json.gz" //:app_test; echo "#### one edit, $s" | sum; python3 "$L/prof.py" "$O/ia-edit-$s.json.gz" | head -14 | sum; git checkout -q -- lib integration_test; bazel shutdown; done
cd "$B"; bz build //apps/flavored/... //apps/sub/...; bazel shutdown; rc=0; bazel test --local_test_jobs=1 --test_output=errors //apps/flavored:dev_test //apps/flavored:prod_test //apps/sub/... >/tmp/t.log 2>&1 || rc=$?; grep -E "^//|^Executed|^ERROR" /tmp/t.log | sum; [ $rc = 0 ] || tail -80 /tmp/t.log; exit $rc
