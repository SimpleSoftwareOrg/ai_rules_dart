#!/usr/bin/env bash
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc # setup-bazel names one output base, which two workspaces would share
T="$RUNNER_TEMP"; OUT="$GITHUB_WORKSPACE/optlab-out"; S="$GITHUB_STEP_SUMMARY"
python3 "$HEAD/.optlab/gen.py" "$T/ws" "$BASE" --packages 2 --files 5
cd "$T/ws"; OB=$(bazel info output_base 2>/dev/null)
bazel build //packages/pkg0:a_test 2>&1 | tail -3
D="bazel-bin/external/ai_rules_flutter++flutter+deps__flutter"
ls "$D"; du -shL "$D"/flutter.flutter.kmod "$D"/flutter.flutter.koutline; find -L "$D"/flutter.flutter.kmod -type f | wc -l
again() { bazel shutdown; chmod -R u+w "$D"; rm -rf "$D"/flutter.flutter*; }
# 1. What a release that carried the compiled framework modules would save: both sides take the tools from one disk
# cache, only B may take Dart kernels from it, and the workspace's own code is new in every round.
DC="$T/dc"; cd "$T/ws"
bazel clean; bazel test --disk_cache="$DC" //packages/pkg0:a_test 2>&1 | tail -3; bazel build --disk_cache="$DC" -c dbg //app:app 2>&1 | tail -2
echo "modules of hosted and SDK packages, as a tar.gz:"
for c in fastbuild dbg; do tar -C "$(dirname "$(readlink -f bazel-bin)" | sed "s/k8-[a-z]*$/k8-$c/")/bin/external" -cf - $(cd "$(dirname "$(readlink -f bazel-bin)" | sed "s/k8-[a-z]*$/k8-$c/")/bin/external" && find . \( -name '*.kmod' -o -name '*.koutline' \) -prune) 2>/dev/null | gzip -6 | wc -c || true; done
NEW="cd $T/ws && echo \"// \$RANDOM\$RANDOM\" >> packages/pkg0/lib/src/f0.dart && bazel clean"
NC="--modify_execution_info=^Dart(Kernel|Outline).*=+no-cache"
cd "$GITHUB_WORKSPACE"
python3 "$AB" --name first_test_with_compiled_framework --pairs 5 --warmup 0 --prep-a "$NEW" --prep-b "$NEW" \
  --a "cd $T/ws && bazel test --disk_cache=$DC '$NC' //packages/pkg0:a_test" --b "cd $T/ws && bazel test --disk_cache=$DC //packages/pkg0:a_test"
python3 "$AB" --name first_debug_app_with_compiled_framework --pairs 5 --warmup 0 --prep-a "$NEW" --prep-b "$NEW" \
  --a "cd $T/ws && bazel build --disk_cache=$DC -c dbg '$NC' //app:app" --b "cd $T/ws && bazel build --disk_cache=$DC -c dbg //app:app"
cd "$T/ws" && eval "$NEW" && bazel test --disk_cache="$DC" "$NC" //packages/pkg0:a_test 2>&1 | grep -i "processes\|passed"; eval "$NEW" && bazel test --disk_cache="$DC" //packages/pkg0:a_test 2>&1 | grep -i "processes\|passed"
# The rest explores the compile itself; a failure there does not undo what is above.
set +e; cd "$T/ws"; bazel build //packages/pkg0:a_test 2>&1 | tail -1
# 2. The phases of the compile of `package:flutter`, from the worker's own timing line.
for f in 256 0; do
  again; rm -f "$OB"/bazel-workers/*.log
  /usr/bin/time -v bazel build //packages/pkg0:a_test --worker_extra_flag=DartKernel=--worker-timing --worker_extra_flag=DartKernel=--keep-module-min-sources=$f 2>&1 | grep "Elapsed\|wall" | tail -2
  echo "== keep-module-min-sources=$f"; grep -h "flutter" "$OB"/bazel-workers/*DartKernel*.log | cut -c1-1500 | head -5
  for p in $(pgrep -f 'module_compiler'); do echo "worker $p RSS $(grep VmRSS /proc/$p/status)"; done
done
# 3. Once more outside Bazel, with a CPU profile.
again
bazel build -s --strategy=DartKernel=local --spawn_strategy=local //packages/pkg0:a_test > "$T/s.log" 2>&1 || { tail -40 "$T/s.log"; exit 1; }
python3 "$HEAD/.optlab/replay.py" "$T/s.log" DartKernel "$T" fl "SUBCOMMAND: # @@ai_rules_flutter++flutter+deps__flutter//:flutter"
cat "$T/fl.sh" | tail -8 | cut -c1-600; tr '\n' ' ' < "$T/fl.params" | cut -c1-200; grep -v "^org\|\.dart\|^--input-source\|^--source" "$T/fl.params" | sort | uniq -c | sort -rn | cut -c1-200 | head -40
run() { chmod -R u+w "$OB/execroot/_main/$D" 2>/dev/null || true; (time bash "$T/fl.sh" "$@") 2>&1 | tail -12; }
run --worker-timing || true
export RULES_DART_WORKER_TIMING=1
sudo apt-get install -y -qq linux-tools-common "linux-tools-$(uname -r)" > "$T/apt.log" 2>&1 || tail -3 "$T/apt.log"
echo 0 | sudo tee /proc/sys/kernel/perf_event_paranoid /proc/sys/kernel/kptr_restrict > /dev/null
perf record -F 250 -g -o "$T/perf.data" bash "$T/fl.sh" 2>&1 | tail -3 || true
echo "== self"; perf report -i "$T/perf.data" --no-children -g none --stdio 2>/dev/null | grep -v '^#' | head -70 || true
echo "== with callees"; perf report -i "$T/perf.data" --children -g none --stdio 2>/dev/null | grep -v '^#' | head -140 | cut -c1-200 || true
# 4. Does the worker gain anything by keeping the module of a package no edit reaches?
export -f again 2>/dev/null || true
PREP="cd $T/ws && bazel shutdown && chmod -R u+w $D && rm -rf $D/flutter.flutter*"
cd "$GITHUB_WORKSPACE"
python3 "$AB" --name flutter_module_keep_256_or_0 --pairs 5 --warmup 0 --prep-a "$PREP && bazel info >/dev/null 2>&1" --prep-b "$PREP && bazel info > /dev/null 2>&1" \
  --a "cd $T/ws && bazel build //packages/pkg0:a_test" --b "cd $T/ws && bazel build //packages/pkg0:a_test --worker_extra_flag=DartKernel=--keep-module-min-sources=0"
exit 0
