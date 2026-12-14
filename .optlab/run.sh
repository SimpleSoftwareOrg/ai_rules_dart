#!/usr/bin/env bash
# Bundle 3: E2 the dependency index read once per digest (e2a), and cheaper keys and SHA-256 on top (e2b), against main; the outputs of E2, E7, E8 and E9 against main's; E10 exploration of the test VM.
set -euo pipefail
. "$HEAD/.optlab/lib.sh"
declare -A SHA=([e2a]=b4bbc1d74def66f0161bb7e903513fea0cfb1476 [e2b]=46e9a01976ad6fd5a1ffb613e2ace9c817016f3f [e7]=e65ea55b4c9b0a999b0ecc458b5d4ec6f5253638 [e8]=1034770d6fa2153734e7c24981e14a2e69cb6a78 [e9]=945ab99558d9dc1a96029976e7d0934b503c0472)
DEF=--@rules_dart//dart:extra_dart_defines; declare -A REPO=([main]="$BASE")
for v in e2a e2b e7 e8 e9; do git -C "$HEAD" worktree add --detach "$T/r-$v" "${SHA[$v]}" >/dev/null; REPO[$v]="$T/r-$v"; done
make() { gen "$T/$1" "${REPO[$1]}" --libraries=600 --lines=150000 --package-test; }
for v in main e2a e2b; do make $v; (cd "$T/$v"; bazel build //tests:all "${timing_flags[@]}" 2>&1 | tail -2); done
cd "$GITHUB_WORKSPACE"
all() { echo "cd $T/$1 && bazel build //tests:all $DEF=N=\$(date +%s%N) ${timing_flags[*]}"; }
modules() {
  python3 "$HEAD/.optlab/abn.py" e2_modules_warm 9 1 "main=$(all main)" "e2a=$(all e2a)" "e2b=$(all e2b)"; free -m
  for v in main e2a e2b; do { echo "### phases of $v, every request since the start"; echo '```'; phases "$(cd "$T/$v"; bazel info output_base 2>/dev/null)" | grep -A3 module_compiler; echo '```'; } | tee -a "$SUM"; done
}
outputs() {
  (cd "$T/main"; bazel build //tests:all $DEF=N=7 2>&1 | tail -1); digests "$T/sums-main" 2000 "$T/main" //tests:t0_test "$DEF=N=7" . | tee -a "$SUM"; sed 's/^.*\.//' "$T/sums-main" | sort | uniq -c | sort -rn | head -12
  for v in e2a e2b e7 e8 e9; do [ -d "$T/$v" ] || make $v; (cd "$T/$v"; bazel build //tests:all $DEF=N=7 2>&1 | tail -1); digests "$T/sums-$v" 2000 "$T/$v" //tests:t0_test "$DEF=N=7" . ; (cd "$T/$v"; bazel shutdown)
    # only the files of the generated packages: the tools themselves differ, that is the point
    grep -E '  \./(l[0-9]+|tests)/' "$T/sums-main" > "$T/x"; grep -E '  \./(l[0-9]+|tests)/' "$T/sums-$v" > "$T/y"; [ "$(wc -l < "$T/x")" -ge 2000 ]
    if cmp -s "$T/x" "$T/y"; then echo "$v: outputs identical to main's, $(wc -l < "$T/x") files"; else echo "$v: OUTPUTS DIFFER, $(diff "$T/x" "$T/y" | grep -c '^>') files"; diff "$T/x" "$T/y" | head -8; touch "$T/differ"; fi | tee -a "$SUM"; done
  [ ! -e "$T/differ" ]
}
sha() {
D=$(dirname "$(find "$(cd "$T/main"; bazel info output_base 2>/dev/null)/external/" -path '*bin/dartvm' | head -1)")
for v in base head; do R=$([ $v = base ] && echo "$BASE" || echo "$HEAD"); mkdir -p "$T/s$v"; cat > "$T/s$v/s.dart" <<DART
import 'dart:io'; import 'dart:typed_data'; import '$R/rules_dart/dart/private/tools/lib/worker_protocol.dart';
String hex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
void main(List<String> a) {
  final all = File(a[0]).readAsBytesSync();
  for (final n in [0, 1, 55, 56, 63, 64, 65, 119, 120, 1000, 65537, all.length]) print('\$n \${hex(sha256Of(Uint8List.sublistView(all, 0, n)))}');
  for (final n in [200, 65536, all.length]) { final m = Uint8List.sublistView(all, 0, n); final r = 60000000 ~/ n + 1;
    for (var i = 0; i < r ~/ 5 + 1; i++) sha256Of(m);
    final w = Stopwatch()..start(); for (var i = 0; i < r; i++) sha256Of(m);
    stderr.writeln('$v n=\$n \${(n * r / w.elapsedMicroseconds).toStringAsFixed(1)} MB/s'); }
}
DART
"$D/dart" compile exe "$T/s$v/s.dart" -o "$T/s$v/s" >/dev/null; done
head -c 3000001 /dev/urandom > "$T/rnd"
for i in 1 2 3; do "$T/sbase/s" "$T/rnd" > "$T/o1" 2>>"$T/mb"; "$T/shead/s" "$T/rnd" > "$T/o2" 2>>"$T/mb"; done
cmp "$T/o1" "$T/o2" && tail -1 "$T/o2" && sha256sum "$T/rnd"
{ echo '### SHA-256'; echo '```'; sort "$T/mb"; echo '```'; } | tee -a "$SUM"
}
vmflags() { # exploration: where a test's VM time goes, and VM flags through DART_VM_OPTIONS
  cd "$T/main"; bazel run --script_path="$T/t0.sh" //tests:t0_test 2>&1 | tail -1; cd "$GITHUB_WORKSPACE"
  for i in 1 2 3; do bash -c "time bash $T/t0.sh >/dev/null 2>&1" 2>&1 | paste -sd' '; done | tee -a "$SUM"
  f() { echo "DART_VM_OPTIONS='$1' bash $T/t0.sh"; }
  python3 "$HEAD/.optlab/abn.py" e10_vm_flags 16 1 "none=bash $T/t0.sh" "semi_initial_8=$(f --new_gen_semi_initial_size=8)" "semi_initial_16=$(f --new_gen_semi_initial_size=16)" "no_background_compilation=$(f --no-background-compilation)" "one_scavenger=$(f --scavenger_tasks=0,--marker_tasks=0)" "opt_threshold_high=$(f --optimization_counter_threshold=1000000)"
  strace -f -tt -T -o "$OUT/t0.full.strace" bash "$T/t0.sh" >/dev/null 2>&1 || true; ls -la "$OUT/t0.full.strace"
}
checks() { cd "$HEAD/rules_dart"; local p=//dart/private/tools; tests $p:module_compiler_test $p:module_closure_test $p:worker_protocol_test $p:kernel_link_test; }
section "E2: warm rebuild of 671 modules" modules
section "E10: the VM of one test (exploration)" vmflags
section "E2 E7 E8 E9: outputs against main" outputs
section "E2: SHA-256" sha
section "E2: tests" checks
sections
