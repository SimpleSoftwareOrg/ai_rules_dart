# flutter_integration_test on Linux, -c dbg: the entry module linked with the closure's modules (B) against a whole-program compile (A).
W=rules_flutter/e2e/integration_linux
for s in a b; do R=$([ $s = a ] && echo "$BASE" || echo "$HEAD"); cd "$R/$W"
  bz build -c dbg --nobuild //:app_test
  t0=$(date +%s.%N); bz build -c dbg --profile="$O/clean-$s.json.gz" //:app_test; echo "**$s clean build (repositories fetched)**: $(echo "$(date +%s.%N)-$t0" | bc) s" | sum
  python3 "$L/prof.py" "$O/clean-$s.json.gz" | sum
  ls -laL bazel-bin/app_test.dill | sum
  t0=$(date +%s.%N); bazel test -c dbg //:app_test --test_output=all >"$O/test-$s.log" 2>&1 && r=PASS && ok=1 || ok= ;  [ -n "$ok" ] || r=FAIL; echo "**$s test run: $r** $(echo "$(date +%s.%N)-$t0" | bc) s" | sum; tail -25 "$O/test-$s.log" | sum
done
[ -n "$ok" ]
E1='sed -i "s|title: '"'"'Integration Linux Counter.*'"'"',|title: '"'"'Integration Linux Counter $RANDOM$RANDOM'"'"',|" lib/main.dart'
E2='echo "// edit $RANDOM$RANDOM" >> integration_test/app_test.dart'
python3 "$AB" --name "edit lib/main.dart (a string in a method body), bazel build -c dbg //:app_test" --pairs 6 --warmup 1 \
  --prep-a "cd $BASE/$W; $E1" --prep-b "cd $HEAD/$W; $E1" --a "cd $BASE/$W; bazel build --disk_cache= -c dbg //:app_test" --b "cd $HEAD/$W; bazel build --disk_cache= -c dbg //:app_test"
python3 "$AB" --name "edit integration_test/app_test.dart, bazel build -c dbg //:app_test" --pairs 5 --warmup 0 \
  --prep-a "cd $BASE/$W; $E2" --prep-b "cd $HEAD/$W; $E2" --a "cd $BASE/$W; bazel build --disk_cache= -c dbg //:app_test" --b "cd $HEAD/$W; bazel build --disk_cache= -c dbg //:app_test"
for s in a b; do R=$([ $s = a ] && echo "$BASE" || echo "$HEAD"); cd "$R/$W"; eval "$E1"; bz build -c dbg --profile="$O/edit-$s.json.gz" //:app_test; echo "**$s, one edit of lib/main.dart**" | sum; python3 "$L/prof.py" "$O/edit-$s.json.gz" | sum; done
