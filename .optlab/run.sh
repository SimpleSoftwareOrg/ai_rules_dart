#!/usr/bin/env bash
# E7: the outlines a module carries. 0 = main, 1 = their digest comes from their index, 2 = and the kernel copies the file.
set -euo pipefail
. "$HEAD/.optlab/lib.sh"
cd "$HEAD/rules_dart"
bazel test //dart/private/tools:module_compiler_test //dart/private/tools:module_closure_test //dart/private/tools:worker_protocol_test //dart/private/tools:kernel_link_test 2>&1 | tail -8 | tee -a "$SUM"
bazel shutdown
V1="$T/v1"; git -C "$HEAD" worktree add --detach "$V1" bda079847086b90b8b88c7a9a3bcd09d05a32596 >/dev/null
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
python3 - "$T/g0" <<'PY' | tee -a "$SUM"
import os,subprocess,sys
b=subprocess.run(["bazel","info","bazel-bin"],cwd=sys.argv[1],capture_output=True,text=True).stdout.strip()
n=s=0
for r,_,f in os.walk(b,followlinks=False):
    if "/closure/" in r+"/" and "outline.dill" in f: n+=1; s+=os.path.getsize(os.path.join(r,"outline.dill"))
print(f"carried outlines: {n}, {s/1e6:.1f} MB")
PY
