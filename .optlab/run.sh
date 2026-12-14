#!/usr/bin/env bash
# E2: the module compiler's `read` phase. 0 = main, 1 = each dependency index read once by its digest, 2 = and cheaper keys, SHA-256.
set -euo pipefail
. "$HEAD/.optlab/lib.sh"
cd "$HEAD/rules_dart"
bazel test //dart/private/tools:module_compiler_test //dart/private/tools:module_closure_test //dart/private/tools:worker_protocol_test //dart/private/tools:kernel_link_test 2>&1 | tail -8 | tee -a "$SUM"
bazel shutdown
V1="$T/v1"; git -C "$HEAD" worktree add --detach "$V1" b4bbc1d74def66f0161bb7e903513fea0cfb1476 >/dev/null
gen "$T/g0" "$BASE" --libraries=600 --lines=150000 --package-test
gen "$T/g1" "$V1" --libraries=600 --lines=150000 --package-test
gen "$T/g2" "$HEAD" --libraries=600 --lines=150000 --package-test
for v in 0 1 2; do (cd "$T/g$v"; bazel build //tests:all 2>&1 | tail -2); done
AB="python3 $AB"; cd "$GITHUB_WORKSPACE"; DEF=--@rules_dart//dart:extra_dart_defines
all() { echo "cd $T/g$1 && bazel build //tests:all $DEF=N=\$(date +%s%N) ${timing_flags[*]}"; }
$AB --name modules_0_1 --pairs 6 --a "$(all 0)" --b "$(all 1)"
$AB --name modules_0_2 --pairs 6 --a "$(all 0)" --b "$(all 2)"
for v in 0 1 2; do { echo "### phases of arm $v (all requests since the start)"; echo '```'; phases "$(cd "$T/g$v"; bazel info output_base 2>/dev/null)"; echo '```'; } | tee -a "$SUM"; done
edit() { echo "cd $T/g$1 && python3 -c \"import re,time;p='l29/p29_0/lib/x.dart';s=open(p).read();s=re.sub(r'(int f\\(int x\\) \\{)( /\\*e\\d+\\*/ print\\(\\d+\\);)?',lambda m:m.group(1)+' /*e%d*/ print(%d);'%(time.time_ns(),time.time_ns()),s,count=1);open(p,'w').write(s)\""; }
one() { echo "cd $T/g$1 && bazel build //tests:t0_test"; }
for v in 0 1 2; do (cd "$T/g$v"; bazel build //tests:all 2>&1 | tail -1); done
$AB --name body_edit_top_0_2 --pairs 20 --prep-a "$(edit 0)" --prep-b "$(edit 2)" --a "$(one 0)" --b "$(one 2)"
# the same outputs
for v in 0 2; do (cd "$T/g$v"; git init -q . 2>/dev/null || true; cp "$T/g0/l29/p29_0/lib/x.dart" /tmp/x.dart; cp /tmp/x.dart l29/p29_0/lib/x.dart; bazel build //tests:all $DEF=N=7 2>&1 | tail -1; cd "$(bazel info bazel-bin $DEF=N=7 2>/dev/null)"; find -L l* tests -type f \( -path '*.kmod/*' -o -path '*.outline/*' -o -name '*.dill' -o -name 'index.json' \) | sort | xargs sha256sum > "$T/sums$v"; wc -l "$T/sums$v"); done
diff "$T/sums0" "$T/sums2" > "$T/sumdiff" && echo "outputs: identical, $(wc -l < "$T/sums0") files" | tee -a "$SUM" || { echo "outputs differ: $(wc -l < "$T/sumdiff")" | tee -a "$SUM"; head -20 "$T/sumdiff"; }
# SHA-256 by itself, compiled as the module compiler is
D=$(dirname "$(find "$(cd "$T/g0"; bazel info output_base 2>/dev/null)/external/" -path '*bin/dartvm' | head -1)")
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
