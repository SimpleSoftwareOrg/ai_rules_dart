#!/usr/bin/env bash
# The Linux desktop bundle: compiled bundler, no engine headers in the bundle, headers for the compile and libraries for the link (B).
set -euo pipefail
source "$HEAD/.optlab/lib/sides.sh"
L="$HEAD/.optlab/lib"; O="$GITHUB_WORKSPACE/optlab-out"; mkdir -p "$O"; sum() { tee -a "$GITHUB_STEP_SUMMARY"; }
printf 'common --noshow_progress\ncommon --color=no\nbuild --disk_cache=/tmp/disk\n' >> ~/.bazelrc
bz() { bazel "$@" >/tmp/b.log 2>&1 || { tail -80 /tmp/b.log; exit 1; }; }
XA="$BASE/rules_flutter/e2e/linux_example" XB="$HEAD/rules_flutter/e2e/linux_example"
for m in dbg opt; do for s in A B; do d=X$s; cd "${!d}"
  bz build -c $m --profile="$O/clean-$m-$s.json.gz" --execution_log_json_file=/tmp/x.json //:app
  echo "#### $m, first build, $s" | sum; python3 "$L/prof.py" "$O/clean-$m-$s.json.gz" | head -30 | sum; python3 "$L/execlog.py" /tmp/x.json | grep -E "mnemonic|---|CppCompile|CppLink|Bundle" | sum
  rm -rf "/tmp/$m$s"; cp -rL "$(bazel info -c $m bazel-bin 2>/dev/null)/app" "/tmp/$m$s"; (cd "/tmp/$m$s"; echo "bundle $m $s: $(find . -type f | wc -l) files, $(du -sb . | cut -f1) bytes" | sum); done
  echo "only in one bundle, or different ($m):" | sum; diff -rq "/tmp/${m}A" "/tmp/${m}B" | sed "s|/tmp/||g" | sum || true; done
(cd /tmp/optA && find . -name "*.h" | head -40 | sum)
ls -la "$XA/linux/runner"
E1='sed -i "s|^void main() .*|void main() { print($RANDOM$RANDOM); runApp(const MyApp()); }|" lib/main.dart'
grep -n "main()" "$XA/lib/main.dart"
E1='echo "// $RANDOM$RANDOM" >> lib/main.dart; echo "void x$RANDOM$RANDOM() {}" >> lib/main.dart'
E2='echo "static int x$RANDOM$RANDOM __attribute__((unused)) = 1;" >> linux/runner/my_application.cc'
python3 "$AB" --name "Linux debug bundle after a Dart edit" --pairs 15 --warmup 2 --prep-a "cd $XA; $E1" --prep-b "cd $XB; $E1" --a "cd $XA; bazel build --disk_cache= --norun_validations -c dbg //:app" --b "cd $XB; bazel build --disk_cache= --norun_validations -c dbg //:app"
python3 "$AB" --name "Linux debug bundle after a C++ edit of the runner" --pairs 15 --warmup 2 --prep-a "cd $XA; $E2" --prep-b "cd $XB; $E2" --a "cd $XA; bazel build --disk_cache= --norun_validations -c dbg //:app" --b "cd $XB; bazel build --disk_cache= --norun_validations -c dbg //:app"
for s in A B; do d=X$s; cd "${!d}"; eval "$E1"; eval "$E2"; bz build --disk_cache= --norun_validations -c dbg --profile="$O/edit-$s.json.gz" --execution_log_json_file=/tmp/x.json //:app; echo "#### both edits, $s" | sum; python3 "$L/prof.py" "$O/edit-$s.json.gz" | sum;  python3 "$L/execlog.py" /tmp/x.json | sum; done
cd "$XB"; git checkout -q lib linux; bazel test //... --test_output=errors 2>&1 | tail -20 | sum; bazel shutdown; cd "$XA"; bazel shutdown
cd "$HEAD/rules_flutter/e2e/integration_linux"; bazel test //... --test_output=errors 2>&1 | tail -10 | sum; bazel shutdown
cd "$HEAD/rules_flutter"; bazel test --build_tests_only //flutter/tests/... //flutter/private/tools/... 2>&1 | tail -60 | grep -v "PASSED" | sum
