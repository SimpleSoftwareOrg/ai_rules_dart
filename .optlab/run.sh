#!/usr/bin/env bash
# E0: where the time goes in a 600-library, 150,000-line Dart graph with tests and binaries.
set -euo pipefail
. "$HEAD/.optlab/lib.sh"
gen "$T/g" "$HEAD" --libraries=600 --lines=150000 --package-test --binary
cd "$T/g"
OB=$(bazel info output_base 2>/dev/null)
B() { bazel "$@" 2>&1 | tail -15; }
time B build --profile="$OUT/first.gz" //... "${timing_flags[@]}"
{ echo '### first build (tools included)'; prof "$OUT/first.gz"; } >> "$SUM"
rm -f "$OB"/bazel-workers/*.log; bazel shutdown
run() { # name, target..., after -- flags
  local name=$1; shift
  echo "=== $name"; rm -f "$OB"/bazel-workers/*.log
  B build --profile="$OUT/$name.gz" "${timing_flags[@]}" "$@"
  { echo "### $name"; prof "$OUT/$name.gz"; echo '```'; phases "$OB"; echo '```'; } | tee -a "$SUM"
}
D=--@rules_dart//dart:extra_dart_defines
run modules_cold_workers //tests:all $D=N=1
run modules_warm_workers //tests:all $D=N=2
run bins $D=N=2 //bin:all
mkdir -p "$OUT/workers"; cp "$OB"/bazel-workers/*.log "$OUT/workers/" || true
python3 - <<'PY'
p="l0/p0_0/lib/x.dart"; s=open(p).read()
open("/tmp/orig","w").write(s); open(p,"w").write(s.replace("int f(int x) {","int f(int x) {\n  final benchEdit = 1;",1))
PY
run body_edit $D=N=2 //tests:all
echo 'int benchApi([int a = 1]) => a;' >> l0/p0_0/lib/x.dart
run api_edit $D=N=2 //tests:all
run noop $D=N=2 //tests:all
for i in 1 2 3; do B test --nocache_test_results --jobs=1 $D=N=2 //tests:all --profile="$OUT/test$i.gz" --test_output=errors --test_summary=detailed; done
{ echo '### tests, one job'; prof "$OUT/test3.gz"; } | tee -a "$SUM"
B test --nocache_test_results --jobs=1 $D=N=2 //tests:t0_test --sandbox_debug --test_output=all || true
LOG=$(bazel info bazel-testlogs $D=N=2 2>/dev/null); cat "$LOG/tests/t0_test/test.log" | head -50
