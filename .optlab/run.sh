#!/usr/bin/env bash
# C13, the rest of C5: dart_js_binary and dart_wasm_binary with the web runner as an AOT snapshot (W1) against main, after a one-line edit in a leaf
# (a number JavaScript can hold this time); and the tests of J1, J2 and W1.
set -euo pipefail
export SECTION_LIMIT=700 SMOKE_LIMIT=700
. "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
cd "$GITHUB_WORKSPACE"; N="$HEAD/.optlab/abn.py"
repo() { [ "$1" = main ] && echo "$BASE" || echo "$T/r-$1"; }
ws() { # NAME VARIANT LIBRARIES TARGET...
  local n=$1 v=$2 l=$3; shift 3; gen "$T/$n" "$(repo "$v")" --libraries="$l" --lines=$((l * 250)) --binary > "$OUT/logs/gen-$n.log" 2>&1 || { tail -50 "$OUT/logs/gen-$n.log"; return 1; }
  python3 - "$T/$n/bin/BUILD.bazel" <<'PY'
import re, sys
p = sys.argv[1]; s = open(p).read(); deps = re.search(r"    deps = \[.*?\],\n", s, re.S)[0]
s = s.replace('"dart_binary")', '"dart_binary", "dart_js_binary", "dart_wasm_binary")', 1)
for rule in ("js", "wasm"): s += f'\ndart_{rule}_binary(\n    name = "{rule}",\n    main = "main.dart",\n{deps})\n'
s += f'\ndart_binary(\n    name = "aot",\n    main = "main.dart",\n    compile_mode = "aot-snapshot",\n{deps})\n'
open(p, "w").write(s)
PY
  (cd "$T/$n"; bz build --disk_cache="$T/dc" "$@")
}
down() { local v; for v in "$@"; do (cd "$T/$v" && bazel shutdown); done; }
e() { echo "$(edit "$T/$1") && cd $T/$1 && bazel build $2"; }
we() { echo "cd $T/$1 && python3 -c \"import re,time;p='l0/p0_0/lib/x.dart';s=open(p).read();n=time.time_ns()%1000003;s=re.sub(r'(int f\\(int x\\) \\{)( /\\*e\\d+\\*/ print\\(\\d+\\);)?',lambda m:m.group(1)+' /*e%d*/ print(%d);'%(n,n),s,count=1);open(p,'w').write(s)\" && bazel build $2"; }
out() { (cd "$T/$1" && bazel cquery "$2" --output=files 2>/dev/null | sed "s|^|$(cd "$T/$1" && bazel info execution_root 2>/dev/null)/|"); }
same() { # TARGET WORKSPACE WORKSPACE...: the same text in each, then the same files
  local t=$1 a=$2 v f; shift 2; for v in "$a" "$@"; do cp "$T/$a/l0/p0_0/lib/x.dart" "$T/x.same"; cp "$T/x.same" "$T/$v/l0/p0_0/lib/x.dart"; (cd "$T/$v"; bz build "$t"); out "$v" "$t" | grep -E '\.(jit|js|map|wasm|mjs|aot)$|/exe' | sort | xargs sha256sum | sed -E 's|  .*/|  |' > "$T/sum-$v"; done
  cat "$T/sum-$a"; for v in "$@"; do if cmp -s "$T/sum-$a" "$T/sum-$v"; then echo "$t: $a and $v give the same bytes" | tee -a "$SUM"; else echo "$t: $a and $v DIFFER" | tee -a "$SUM"; cat "$T/sum-$v"; fi; done
}
first() {
  sudo apt-get install -y -qq strace > "$OUT/logs/apt.log" 2>&1 || true
  local v; for v in jitwrap jitlink webaot; do git -C "$HEAD" worktree add --detach "$T/r-$v" "origin/optlab/L3/v-$v" > /dev/null; done
  ws a60 main 60 //bin:js //bin:wasm; ws d60 webaot 60 //bin:js //bin:wasm
  bash -c "$(we a60 //bin:js)"; bash -c "$(we d60 //bin:js)"
}
inside() { local w t; for w in a60 d60; do for t in js wasm; do python3 "$HEAD/.optlab/life_actions.py" "$T/$w" "//bin:$t" DartCompileWeb; done; done; }
jit60() { python3 "$N" jit_60 14 1 "main=$(e a60 //bin:jit)" "j1=$(e b60 //bin:jit)" "j2=$(e c60 //bin:jit)"; same //bin:jit a60 b60 c60; }
web60() { python3 "$N" js_60 14 1 "main=$(we a60 //bin:js)" "w1=$(we d60 //bin:js)"; python3 "$N" wasm_60 12 1 "main=$(we a60 //bin:wasm)" "w1=$(we d60 //bin:wasm)"; same //bin:js a60 d60; same //bin:wasm a60 d60; }
jit600() { down a60 b60 c60 d60; ws a600 main 600 //bin:jit; ws b600 jitwrap 600 //bin:jit; ws c600 jitlink 600 //bin:jit; python3 "$N" jit_600 10 1 "main=$(e a600 //bin:jit)" "j1=$(e b600 //bin:jit)" "j2=$(e c600 //bin:jit)"; down a600 b600 c600; }
tj() { cd "$T/r-$1/rules_dart"; tests --disk_cache="$T/dc" //dart/tests:dart_binary_test //dart/tests:compile_action_direct //dart/tests:compile_wrapper_test //dart/tests:jit_fallback_test //dart/tests:jit_lock_timeout_test //dart/private/tools:app_jit_snapshot_test //dart/private/tools:app_jit_snapshot_guard_test //dart/private/tools:jit_policy_test //dart/private/tools:app_jit_aot_args_test; }
tj1() { tj jitwrap; }
tj2() { tj jitlink; }
checksw() { cd "$T/r-webaot/rules_dart"; tests --disk_cache="$T/dc" $(bazel query 'filter("web|wasm|js_", tests(//dart/tests/...))' 2>/dev/null) //dart/private/tools:web_compile_runner_test //dart/tests/analyzer_summary_fixture:worker_hardening_test; }
smoke first
section inside inside
section web60 web60
section tests_w1 checksw
section tests_j1 tj1
section tests_j2 tj2
finish
