#!/usr/bin/env bash
# E4: the copy tool (dart_source_set staging, coverage maps) as an AOT snapshot instead of a JIT kernel.
set -euo pipefail
. "$HEAD/.optlab/lib.sh"
cd "$HEAD/rules_dart"
TESTS=$(bazel query 'filter("coverage|source_set|copy_tree|dart_format_direct|srcs_dir", tests(//dart/...))' 2>/dev/null); echo "$TESTS"
bazel test --build_tests_only $TESTS 2>&1 | grep -v '^\[' | tail -40 | tee -a "$SUM"
bazel shutdown
sets() { python3 - "$1" <<'PY'
import os,sys
os.chdir(sys.argv[1]); b='load("@rules_dart//dart:defs.bzl", "dart_source_set")\n'
for i in range(40):
    os.makedirs(f"sets/s{i}/lib",exist_ok=True)
    for j in range(10): open(f"sets/s{i}/lib/f{j}.dart","w").write(f"int f{j}() => {i};\n"*100)
    b+=f'dart_source_set(name="s{i}_set", srcs=glob(["s{i}/lib/*.dart"]))\n'
open("sets/BUILD.bazel","w").write(b)
PY
}
for v in a b; do R=$([ $v = a ] && echo "$BASE" || echo "$HEAD"); gen "$T/g$v" "$R" --libraries=600 --lines=150000 --package-test; sets "$T/g$v"; (cd "$T/g$v"; bazel build //tests:all //sets:all 2>&1 | tail -2; bazel build --collect_code_coverage --instrumentation_filter=// //tests:all 2>&1 | tail -2); done
AB="python3 $AB"; cd "$GITHUB_WORKSPACE"
touchall() { echo "cd $T/g$1 && for f in sets/s*/lib/f0.dart; do echo \"// \$(date +%s%N)\" > \$f; done"; }
$AB --name forty_source_sets --pairs 10 --prep-a "$(touchall a)" --prep-b "$(touchall b)" --a "cd $T/ga && bazel build //sets:all" --b "cd $T/gb && bazel build //sets:all"
edit() { echo "cd $T/g$1 && python3 -c \"import re,time;p='l0/p0_0/lib/x.dart';s=open(p).read();s=re.sub(r'(int f\\(int x\\) \\{)( /\\*e\\d+\\*/ print\\(\\d+\\);)?',lambda m:m.group(1)+' /*e%d*/ print(%d);'%(time.time_ns(),time.time_ns()),s,count=1);open(p,'w').write(s)\""; }
C="--collect_code_coverage --instrumentation_filter=// //tests:all"
$AB --name coverage_build_body_edit --pairs 10 --prep-a "$(edit a)" --prep-b "$(edit b)" --a "cd $T/ga && bazel build $C" --b "cd $T/gb && bazel build $C"
for v in a b; do (cd "$T/g$v"; for k in 1 2 3; do bash -c "$(edit $v)"; bazel build $C --profile="$OUT/cov_$v$k.gz" >/dev/null 2>&1; done; { echo "### coverage build after a body edit, arm $v"; prof "$OUT/cov_${v}3.gz"; } | tee -a "$SUM"); done
cp "$T/ga/l0/p0_0/lib/x.dart" "$T/gb/l0/p0_0/lib/x.dart"; cp -r "$T/ga/sets/." "$T/gb/sets/"
for v in a b; do (cd "$T/g$v"; bazel build //sets:all 2>&1 | tail -1; B=$(bazel info bazel-bin 2>/dev/null); cd "$B/sets"; find -L . -type f | sort | xargs sha256sum > "$T/sets_$v"; cd "$T/g$v"; bazel build $C 2>&1 | tail -1; B=$(bazel info bazel-bin --collect_code_coverage --instrumentation_filter=// 2>/dev/null); cd "$B"; find -L tests -name '*coverage_map.json' | sort | xargs sha256sum >> "$T/sets_$v"); done
cmp "$T/sets_a" "$T/sets_b" && echo "outputs identical: $(wc -l < "$T/sets_a") files" | tee -a "$SUM"
grep -c coverage_map "$T/sets_a"
