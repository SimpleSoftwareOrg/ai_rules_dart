#!/usr/bin/env bash
# A debug app with a Dart plugin compiles package:flutter twice, once for the one constant that names the plugin registrant. main against this branch, which compiles that one library twice.
# Every timed build gets a define it never had, so every module compiles; the tools stay (both sides keep Starlark flags out of the exec configuration, as dart/consumer.bazelrc does).
set -euo pipefail
. "$HEAD/.optlab/sections.sh"
export OUT="$GITHUB_WORKSPACE/optlab-out" RC="$RUNNER_TEMP/rc"
ws() { [ "$1" = base ] && echo "$BASE/rules_flutter/e2e/linux_example" || echo "$HEAD/rules_flutter/e2e/linux_example"; }
B() { local s="$1" c="$2"; shift 2; (cd "$(ws "$s")"; bazel --output_base="$RUNNER_TEMP/ob-$s" "$c" --repository_cache="$RC" --color=no --curses=no --incompatible_exclude_starlark_flags_from_exec_config -c dbg "$@"); }
setup() { for s in base head; do cat >> "$(ws $s)/BUILD.bazel" <<'X'

flutter_application(
    name = "app_flutter_dev",
    flavor = "dev",
    package_name = "linux_example",
    main = "lib/main.dart",
    pub_packages = "@deps//packages",
    tags = ["manual"],
    deps = ["//dart_registration_plugin", "@deps//:flutter"],
)

debug_kernel(name = "dev_debug_kernel", app = ":app_flutter_dev", tags = ["manual"])
X
done; }
build() { # SIDE LABEL DEFINE TARGET
  local s="$1" l="$2" v="$3" a; shift 3; a=$(python3 -c 'import time; print(time.time())')
  B "$s" build "--@rules_flutter//flutter:extra_dart_defines=OPTLAB=$v" --profile="$OUT/$l-$s.json.gz" "$@" > "$OUT/$l-$s.log" 2>&1 || { tail -60 "$OUT/$l-$s.log"; return 1; }
  python3 - "$a" "$l" "$s" "$OUT/$l-$s.json.gz" "$OUT/times.tsv" <<'P'
import gzip, json, sys, time
a, l, s, prof, out = sys.argv[1:]; sec = time.time() - float(a); e = json.load(gzip.open(prof))["traceEvents"]
k = [(x["dur"] / 1e6, x["name"]) for x in e if x.get("cat") == "action processing" and x.get("args", {}).get("mnemonic") == "DartKernel"]
f = [d for d, n in k if "deps__flutter/flutter." in n or "flutter.app_debug" in n and "deps__flutter" in n or "deps__flutter" in n and "/flutter." in n]
t = [d for d, n in k if "flutter_registrant" in n]
row = [l, s, "%.2f" % sec, str(len(k)), "%.2f" % sum(d for d, _ in k), "%.2f" % sum(f), "%.2f" % sum(t)]; print("\t".join(row)); open(out, "a").write("\t".join(row) + "\n")
P
}
first() { for s in base head; do build $s first first //:app_debug_kernel //:dev_debug_kernel; done; python3 "$HEAD/.optlab/prof.py" "$OUT/first-base.json.gz" "first base" 30; python3 "$HEAD/.optlab/prof.py" "$OUT/first-head.json.gz" "first head" 12; }
pairs() { # KIND N TARGETS
  local k="$1" n="$2" i o; shift 2
  for i in $(seq 1 "$n"); do o="base head"; [ $((i % 2)) = 0 ] && o="head base"; for s in $o; do build "$s" "$k$i" "$k$i" "$@"; done; done
  python3 - "$OUT/times.tsv" "$k" <<'P'
import re, statistics as st, sys
r = [l.rstrip("\n").split("\t") for l in open(sys.argv[1])]; g = lambda s, i: [float(x[i]) for x in r if re.fullmatch(sys.argv[2] + r"\d+", x[0]) and x[1] == s]
for i, what in [(2, "build, s"), (3, "module compiles"), (4, "their action time, s"), (5, "of it package:flutter, s"), (6, "of it the twin, s")]:
    a, b = g("base", i), g("head", i); print("%s, %s: base %.2f (%.2f-%.2f), head %.2f (%.2f-%.2f), head less in %d of %d" % (sys.argv[2], what, st.median(a), min(a), max(a), st.median(b), min(b), max(b), sum(y < x for x, y in zip(a, b)), len(a)))
P
}
app() { pairs app 10 //:app_debug_kernel; }
flavour() { pairs flavour 10 //:dev_debug_kernel; }
same() { for s in base head; do build $s same same //:app_debug_kernel //:dev_debug_kernel; (cd "$(ws $s)"; for t in app_debug_kernel dev_debug_kernel; do f=$(B $s cquery "--@rules_flutter//flutter:extra_dart_defines=OPTLAB=same" --output=files "//:$t" 2> /dev/null | sed -n 1p); cp "$(cd "$(ws $s)" && readlink bazel-out | sed 's,/bazel-out$,,')/$f" "$OUT/$t-$s.dill"; done); done
  for t in app_debug_kernel dev_debug_kernel; do sha256sum "$OUT/$t-base.dill" "$OUT/$t-head.dill"; stat -c '%s %n' "$OUT/$t-base.dill" "$OUT/$t-head.dill"; cmp "$OUT/$t-base.dill" "$OUT/$t-head.dill" && echo "$t identical"; done; rm -f "$OUT"/*.dill; }
consistency() { B head test //:kernel_consistency_test | tail -25; }
unit() { cd "$HEAD/rules_flutter"; last 60 bazel --output_base="$RUNNER_TEMP/ob-t" test --repository_cache="$RC" --color=no --curses=no --build_tests_only --test_output=errors //flutter/tests:all; }
section setup setup
section unit unit
finish
