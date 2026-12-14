#!/usr/bin/env bash
# E8: 0 = main, 1 = one pass over the carried modules, 2 = and the linker gathers small kernels.
set -euo pipefail
. "$HEAD/.optlab/lib.sh"
V1=$T/v1; git -C "$HEAD" worktree add --detach "$V1" b481dd95c4894dfa4c7971a7482fb075806757af >/dev/null
cd "$HEAD/rules_dart"
bazel test //dart/private/tools:module_compiler_test //dart/private/tools:module_closure_test //dart/private/tools:kernel_link_test 2>&1 | tail -6 | tee -a "$SUM"
bazel shutdown
AB="python3 $AB"; DEF=--@rules_dart//dart:extra_dart_defines
gen "$T/g0" "$BASE" --libraries=600 --lines=150000 --package-test; gen "$T/g1" "$V1" --libraries=600 --lines=150000 --package-test; gen "$T/g2" "$HEAD" --libraries=600 --lines=150000 --package-test
for v in 0 1 2; do (cd "$T/g$v"; bazel build //tests:all "${timing_flags[@]}" 2>&1 | tail -2); done
cd "$GITHUB_WORKSPACE"
all() { echo "cd $T/g$1 && bazel build //tests:all $DEF=N=\$(date +%s%N) ${timing_flags[*]}"; }
$AB --name modules_0_1 --pairs 6 --a "$(all 0)" --b "$(all 1)"
for v in 0 1; do { echo "### phases of arm $v"; echo '```'; phases "$(cd "$T/g$v"; bazel info output_base 2>/dev/null)"; echo '```'; } | tee -a "$SUM"; done
edit() { echo "cd $T/g$1 && python3 -c \"import re,time;p='l0/p0_0/lib/x.dart';s=open(p).read();s=re.sub(r'(int f\\(int x\\) \\{)( /\\*e\\d+\\*/ print\\(\\d+\\);)?',lambda m:m.group(1)+' /*e%d*/ print(%d);'%(time.time_ns(),time.time_ns()),s,count=1);open(p,'w').write(s)\""; }
links() { echo "cd $T/g$1 && bazel build //tests:all ${timing_flags[*]}"; }
(cd "$T/g2"; bazel build //tests:all "${timing_flags[@]}" 2>&1 | tail -1); (cd "$T/g0"; bazel build //tests:all "${timing_flags[@]}" 2>&1 | tail -1)
$AB --name body_edit_20_links_0_2 --pairs 30 --warmup 3 --prep-a "$(edit 0)" --prep-b "$(edit 2)" --a "$(links 0)" --b "$(links 2)"
for v in 0 2; do { echo "### phases of arm $v after the edits"; echo '```'; phases "$(cd "$T/g$v"; bazel info output_base 2>/dev/null)"; echo '```'; } | tee -a "$SUM"; done
cp "$T/g0/l0/p0_0/lib/x.dart" "$T/x"; for v in 0 2; do cp "$T/x" "$T/g$v/l0/p0_0/lib/x.dart"; (cd "$T/g$v"; bazel build //tests:all $DEF=N=7 2>&1 | tail -1; cd "$(bazel info bazel-bin $DEF=N=7 2>/dev/null)"; find -L l* tests -type f \( -path '*.kmod/*' -o -path '*.outline/*' -o -name '*.dill' -o -name 'index.json' -o -name '*unused*' \) | sort | xargs sha256sum > "$T/sums$v"; wc -l "$T/sums$v"); done
diff "$T/sums0" "$T/sums2" > "$T/sumdiff" && echo "outputs: identical, $(wc -l < "$T/sums0") files" | tee -a "$SUM" || { echo "outputs differ: $(wc -l < "$T/sumdiff")" | tee -a "$SUM"; head -20 "$T/sumdiff"; }
