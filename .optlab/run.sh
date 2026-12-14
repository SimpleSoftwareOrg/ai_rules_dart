#!/usr/bin/env bash
# flutter_dev: writing the seed kernel of the stock compiler (A main, B a growing buffer instead of one list per byte, and a URI map that remembers).
set -euo pipefail
source "$HEAD/.optlab/lib/sides.sh"
O="$GITHUB_WORKSPACE/optlab-out"; mkdir -p "$O"; sum() { tee -a "$GITHUB_STEP_SUMMARY"; }
bz() { bazel "$@" >/tmp/b.log 2>&1 || { tail -80 /tmp/b.log; exit 1; }; }
for s in a b; do R=$([ $s = a ] && echo "$BASE" || echo "$HEAD"); cd "$R/rules_flutter"
  cp "$HEAD/.optlab/lib/seed_bench.dart" tools/flutter_dev/tool/seed_bench.dart
  cat >> tools/flutter_dev/BUILD.bazel <<'B'

dart_binary(
    name = "seed_bench",
    package_name = "flutter_dev",
    srcs = _SRCS,
    compile_mode = "exe",
    main = "tool/seed_bench.dart",
    deps = _DEPS,
)
B
  bz build //tools/flutter_dev:seed_bench //tools/flutter_dev:flutter_dev
  cp "$(bazel info execution_root 2>/dev/null)/$(bazel cquery --output=files //tools/flutter_dev:seed_bench 2>/dev/null | head -1)" /tmp/seed_$s
  [ $s = a ] || { bazel test --build_tests_only -k //tools/flutter_dev/... >/tmp/t.log 2>&1 || grep -n -A12 "ERROR" /tmp/t.log | head -80; tail -15 /tmp/t.log | sum; }
  bazel shutdown
done
cd "$BASE/rules_flutter/e2e/stock_dev_loop"
bz build -c dbg '--aspects=@rules_flutter//flutter:dev_files.bzl%flutter_dev_files' --output_groups=+flutter_stock_dev,+flutter_stock_dev_seed,+flutter_stock_dev_generated --build_event_json_file=/tmp/ev.json -- //:app_flutter
K=$(find -L bazel-bin/ -name "*.dill" -size +20M | head -3); ls -laL $K | sum
for s in a b; do mkdir -p /tmp/s$s; for i in 1 2 3; do /tmp/seed_$s /tmp/ev.json //:app_flutter "$PWD" /tmp/s$s | sed "s/^/$s: /" | sum; done; done
cmp /tmp/sa/seed.dill /tmp/sb/seed.dill && echo "seeds identical" | sum
python3 "$AB" --name "flutter_dev: read build events, write the seed" --pairs 15 --warmup 2 --a "/tmp/seed_a /tmp/ev.json //:app_flutter $PWD /tmp/sa" --b "/tmp/seed_b /tmp/ev.json //:app_flutter $PWD /tmp/sb"
cmp /tmp/sa/seed.dill /tmp/sb/seed.dill && echo "seeds identical after the A/B" | sum
